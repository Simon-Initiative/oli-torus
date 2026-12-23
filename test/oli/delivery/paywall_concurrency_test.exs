defmodule Oli.Delivery.PaywallConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Oli.Accounts.User
  alias Oli.Auditing.LogEvent
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.Attempts.Audited, as: AttemptsAudited
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.{Payment, PaymentCodeBatch, PaymentCodeBatches}
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Audited, as: SectionsAudited
  alias Oli.Delivery.Sections.{Enrollment, Section, SectionsProjectsPublications}
  alias Oli.Publishing.Publications.Publication
  alias Oli.Repo

  setup do
    product =
      unboxed(fn ->
        Repo.insert!(%Section{
          title: "Concurrent payment codes",
          slug: "concurrent-payment-codes-#{System.unique_integer([:positive])}",
          type: :blueprint,
          status: :active,
          requires_payment: true,
          amount: Money.new(100, "USD")
        })
      end)

    on_exit(fn ->
      unboxed(fn ->
        Repo.delete_all(from p in Payment, where: p.section_id == ^product.id)
        Repo.delete_all(from b in PaymentCodeBatch, where: b.section_id == ^product.id)
        Repo.delete_all(from s in Section, where: s.id == ^product.id)
      end)
    end)

    %{product: product}
  end

  test "a creator that draws codes another creator has not committed yet starts again with new codes",
       %{product: product} do
    parent = self()

    first =
      Task.async(fn ->
        unboxed(fn ->
          Repo.transaction(fn ->
            Repo.query!("SELECT setseed(0.42)")
            {:ok, created} = Paywall.create_payment_code_batch(product.slug, 5)
            send(parent, :first_inserted)

            receive do
              :commit -> created
            end
          end)
        end)
      end)

    assert_receive :first_inserted, 5_000

    second =
      Task.async(fn ->
        unboxed(fn ->
          %{rows: [[backend_pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:second_backend, backend_pid})
          Repo.query!("SELECT setseed(0.42)")
          Paywall.create_payment_code_batch(product.slug, 5)
        end)
      end)

    assert_receive {:second_backend, second_backend}, 5_000
    await_lock_wait(second_backend)
    send(first.pid, :commit)

    assert {:ok, %{batch: first_batch, payments: first_payments}} = Task.await(first, 5_000)
    assert {:ok, %{batch: second_batch, payments: second_payments}} = Task.await(second, 5_000)

    first_codes = MapSet.new(first_payments, & &1.code)
    second_codes = MapSet.new(second_payments, & &1.code)

    assert MapSet.size(first_codes) == 5
    assert MapSet.size(second_codes) == 5
    assert MapSet.disjoint?(first_codes, second_codes)

    unboxed(fn ->
      assert Repo.all(
               from b in PaymentCodeBatch,
                 where: b.section_id == ^product.id,
                 select: b.id,
                 order_by: b.id
             ) == Enum.sort([first_batch.id, second_batch.id])

      assert Repo.all(
               from p in Payment,
                 where: p.section_id == ^product.id,
                 select: {p.payment_code_batch_id, count(p.id)},
                 group_by: p.payment_code_batch_id,
                 order_by: p.payment_code_batch_id
             ) == Enum.sort([{first_batch.id, 5}, {second_batch.id, 5}])
    end)
  end

  test "two submissions of the same named request create one batch and both return it",
       %{product: product} do
    email = "concurrent-admin-#{System.unique_integer([:positive])}@example.edu"

    on_exit(fn ->
      unboxed(fn -> Repo.delete_all(from a in Oli.Accounts.Author, where: a.email == ^email) end)
    end)

    admin = unboxed(fn -> Repo.insert!(%Oli.Accounts.Author{email: email, name: "Admin"}) end)
    request_id = Ecto.UUID.generate()
    attrs = %{"quantity" => "3", "name" => "Submitted twice"}
    scope = {:template, product.id}
    parent = self()

    first =
      Task.async(fn ->
        unboxed(fn ->
          Repo.transaction(fn ->
            {:ok, created} =
              Paywall.create_named_payment_code_batch(scope, attrs, admin, request_id)

            send(parent, :first_inserted)

            receive do
              :commit -> created
            end
          end)
        end)
      end)

    assert_receive :first_inserted, 5_000

    second =
      Task.async(fn ->
        unboxed(fn ->
          %{rows: [[backend_pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:second_backend, backend_pid})
          Paywall.create_named_payment_code_batch(scope, attrs, admin, request_id)
        end)
      end)

    # The second submission waits on the request id the first has not committed yet.
    assert_receive {:second_backend, second_backend}, 5_000
    await_lock_wait(second_backend)
    send(first.pid, :commit)

    assert {:ok, %{batch: first_batch, code_count: 3}} = Task.await(first, 5_000)
    assert {:ok, %{batch: second_batch, code_count: 3}} = Task.await(second, 5_000)
    assert second_batch.id == first_batch.id

    unboxed(fn ->
      assert [batch_id] =
               Repo.all(
                 from b in PaymentCodeBatch, where: b.section_id == ^product.id, select: b.id
               )

      assert batch_id == first_batch.id

      assert Repo.aggregate(
               from(p in Payment, where: p.payment_code_batch_id == ^batch_id),
               :count
             ) ==
               3
    end)
  end

  describe "redeeming codes while other redemptions and enrollment transfers run" do
    setup %{product: product} do
      marker = "concurrent-redemption-#{System.unique_integer([:positive])}"

      on_exit(fn -> unboxed(fn -> purge_redemption_rows(marker) end) end)

      unboxed(fn ->
        # Courses of one project and publication, so a student's data may move between them
        project =
          Repo.insert!(%Project{
            title: "Concurrent redemption",
            slug: "#{marker}-project",
            version: "1"
          })

        publication =
          Repo.insert!(%Publication{
            project_id: project.id,
            published: DateTime.truncate(DateTime.utc_now(), :second)
          })

        [first_course, second_course] =
          for n <- 1..2 do
            course =
              Repo.insert!(%Section{
                title: "Concurrent redemption #{n}",
                slug: "#{marker}-course-#{n}",
                type: :enrollable,
                status: :active,
                requires_payment: true,
                amount: Money.new(100, "USD"),
                base_project_id: project.id
              })

            Repo.insert!(%SectionsProjectsPublications{
              section_id: course.id,
              project_id: project.id,
              publication_id: publication.id
            })

            course
          end

        [first_student, second_student] =
          for n <- 1..2, do: Repo.insert!(%User{sub: "#{marker}-student-#{n}"})

        enroll = fn student, course ->
          Repo.insert!(%Enrollment{user_id: student.id, section_id: course.id})
        end

        {:ok, %{payments: [first_code, second_code]}} =
          Paywall.create_payment_code_batch(product.slug, 2)

        %{
          first_course: first_course,
          second_course: second_course,
          first_student: first_student,
          second_student: second_student,
          first_enrollment: enroll.(first_student, first_course),
          second_enrollment: enroll.(second_student, second_course),
          classmate_enrollment: enroll.(second_student, first_course),
          first_code: first_code,
          second_code: second_code
        }
      end)
    end

    test "two students redeeming the same code: the first owns it, the second is told it is invalid",
         c do
      first = held(fn -> redeem(c.first_code, c.first_student, c.first_course) end)

      {second, backend_pid} =
        started(fn -> redeem(c.first_code, c.second_student, c.first_course) end)

      second_state = await_lock_wait_or_reply(second, backend_pid)
      send(first.pid, :commit)

      assert {:ok, {:ok, %Payment{}}} = Task.await(first, 5_000)
      second_result = reply(second_state, second)

      assert unboxed(fn -> Repo.get!(Payment, c.first_code.id).enrollment_id end) ==
               c.first_enrollment.id

      assert second_result == {:error, {:invalid_code}}
    end

    test "one student redeeming two codes at the same time pays once", c do
      first = held(fn -> redeem(c.first_code, c.first_student, c.first_course) end)

      {second, backend_pid} =
        started(fn -> redeem(c.second_code, c.first_student, c.first_course) end)

      second_state = await_lock_wait_or_reply(second, backend_pid)
      send(first.pid, :commit)

      assert {:ok, {:ok, %Payment{}}} = Task.await(first, 5_000)
      second_result = reply(second_state, second)

      assert payment_ids_of(c.first_enrollment) == [c.first_code.id]
      assert second_result == {:error, {:already_paid}}
    end

    test "a redemption into an enrollment that a running transfer pays is refused as already paid",
         c do
      card_payment = pay_by_card(c.first_enrollment, c.first_course)

      first = held_before_audit(fn -> transfer(c) end)

      {second, backend_pid} =
        started(fn -> redeem(c.first_code, c.second_student, c.second_course) end)

      second_state = await_lock_wait_or_reply(second, backend_pid)
      send(first.pid, :commit)

      assert {:ok, {:ok, _}} = Task.await(first, 5_000)
      second_result = reply(second_state, second)

      assert payment_ids_of(c.second_enrollment) == [card_payment.id]
      assert second_result == {:error, {:already_paid}}
    end

    test "a transfer into an enrollment that a running redemption pays leaves both payments in place",
         c do
      card_payment = pay_by_card(c.first_enrollment, c.first_course)

      first = held(fn -> redeem(c.first_code, c.second_student, c.second_course) end)
      {second, backend_pid} = started(fn -> transfer(c) end)

      second_state = await_lock_wait_or_reply(second, backend_pid)
      send(first.pid, :commit)

      assert {:ok, {:ok, %Payment{}}} = Task.await(first, 5_000)
      second_result = reply(second_state, second)

      assert payment_ids_of(c.second_enrollment) == [c.first_code.id]
      assert payment_ids_of(c.first_enrollment) == [card_payment.id]
      assert {:ok, _} = second_result
    end

    test "a transfer out of an enrollment that a running redemption pays takes the new payment along",
         c do
      first = held(fn -> redeem(c.first_code, c.first_student, c.first_course) end)
      {second, backend_pid} = started(fn -> transfer(c) end)

      second_state = await_lock_wait_or_reply(second, backend_pid)
      send(first.pid, :commit)

      assert {:ok, {:ok, %Payment{}}} = Task.await(first, 5_000)
      second_result = reply(second_state, second)

      assert payment_ids_of(c.second_enrollment) == [c.first_code.id]
      assert payment_ids_of(c.first_enrollment) == []
      assert {:ok, _} = second_result
    end

    test "a redemption that waits on the student's unenrollment is refused as not enrolled", c do
      first = held_before_audit(fn -> unenroll(c) end)

      {second, backend_pid} =
        started(fn -> redeem(c.first_code, c.first_student, c.first_course) end)

      second_state = await_lock_wait_or_reply(second, backend_pid)
      send(first.pid, :commit)

      assert {:ok, {:ok, %Enrollment{status: :suspended}}} = Task.await(first, 5_000)
      second_result = reply(second_state, second)

      assert unboxed(fn -> Repo.get!(Payment, c.first_code.id).enrollment_id end) == nil
      assert second_result == {:error, {:not_enrolled}}
    end

    test "a transfer that waits on a change to the source enrollment copies the changed state",
         c do
      changed_state = %{"progress" => "changed while the transfer waited"}

      first =
        held(fn -> Sections.update_enrollment(c.first_enrollment, %{state: changed_state}) end)

      {second, backend_pid} = started(fn -> transfer(c) end)

      second_state = await_lock_wait_or_reply(second, backend_pid)
      send(first.pid, :commit)

      assert {:ok, {:ok, %Enrollment{}}} = Task.await(first, 5_000)
      assert {:ok, _} = reply(second_state, second)

      assert unboxed(fn -> Repo.get!(Enrollment, c.second_enrollment.id).state end) ==
               changed_state
    end

    test "a transfer that waits on the student's unenrollment is refused as not enrolled", c do
      assert {:ok, _} = unboxed(fn -> redeem(c.first_code, c.first_student, c.first_course) end)

      first = held_before_audit(fn -> unenroll(c) end)

      {second, backend_pid} = started(fn -> transfer(c) end)

      second_state = await_lock_wait_or_reply(second, backend_pid)
      send(first.pid, :commit)

      assert {:ok, {:ok, %Enrollment{status: :suspended}}} = Task.await(first, 5_000)

      # The facade reports an enrollment that is no longer enrolled as not found
      assert reply(second_state, second) == {:error, :not_found}
      assert payment_ids_of(c.first_enrollment) == [c.first_code.id]
    end
  end

  describe "transferring codes between templates while codes are created" do
    setup :transfer_target

    test "a transfer that starts while codes are being created moves the new batch whole with them",
         %{product: product, target: target} do
      creation = held(fn -> Paywall.create_payment_code_batch(product.slug, 2) end)

      {transfer, backend_pid} =
        started(fn ->
          Paywall.transfer_payment_codes(product.id, target.id, target.base_project_id)
        end)

      transfer_state = await_lock_wait_or_reply(transfer, backend_pid)
      send(creation.pid, :commit)

      assert {:ok, {:ok, %{batch: batch}}} = Task.await(creation, 5_000)
      transfer_result = reply(transfer_state, transfer)

      assert unboxed(fn -> Repo.get!(PaymentCodeBatch, batch.id).section_id end) == target.id

      assert unboxed(fn ->
               Repo.all(
                 from p in Payment,
                   where: p.payment_code_batch_id == ^batch.id,
                   select: p.section_id
               )
             end) == [target.id, target.id]

      assert {:ok, moved} = transfer_result
      assert moved > 0
    end
  end

  describe "exporting a batch while it is transferred to another template" do
    setup :transfer_target

    test "the export reads the batch and its codes as they were when the export started",
         %{product: product, target: target} do
      {:ok, %{batch: batch, payments: payments}} =
        unboxed(fn -> Paywall.create_payment_code_batch(product.slug, 2) end)

      # The summary has been read; the transfer commits before the codes are.
      consume = fn summary, codes ->
        transfer =
          Task.async(fn ->
            unboxed(fn ->
              Paywall.transfer_payment_codes(product.id, target.id, target.base_project_id)
            end)
          end)

        assert {:ok, moved} = Task.await(transfer, 5_000)
        assert moved > 0

        {summary.total_codes, Enum.map(codes, & &1.id)}
      end

      exported =
        unboxed(fn ->
          PaymentCodeBatches.stream_export({:template, product.id}, batch.id, %{}, consume)
        end)

      assert exported == {:ok, {2, payments |> Enum.map(& &1.id) |> Enum.sort()}}
      assert unboxed(fn -> Repo.get!(PaymentCodeBatch, batch.id).section_id end) == target.id
    end
  end

  defp transfer_target(%{product: product}) do
    slug = "concurrent-transfer-target-#{System.unique_integer([:positive])}"
    project_slug = "concurrent-transfer-project-#{System.unique_integer([:positive])}"

    on_exit(fn ->
      unboxed(fn ->
        purge_template(slug)
        purge_project(project_slug, product.id)
      end)
    end)

    target =
      unboxed(fn ->
        project =
          Repo.insert!(%Project{
            title: "Concurrent transfer project",
            slug: project_slug,
            version: "1",
            allow_transfer_payment_codes: true
          })

        Repo.update_all(from(s in Section, where: s.id == ^product.id),
          set: [base_project_id: project.id]
        )

        Repo.insert!(%Section{
          title: "Concurrent transfer target",
          slug: slug,
          type: :blueprint,
          status: :active,
          requires_payment: true,
          amount: Money.new(100, "USD"),
          base_project_id: project.id
        })
      end)

    %{target: target}
  end

  defp redeem(code, student, course),
    do: Paywall.redeem_code(Payment.to_human_readable(code.code), student, course.slug)

  defp transfer(c),
    do:
      AttemptsAudited.transfer_enrollment(
        Oli.TestHelpers.audit_context(),
        c.first_course,
        c.first_student.id,
        c.second_course,
        c.second_student.id
      )

  defp unenroll(c),
    do:
      SectionsAudited.suspend_enrollment(
        Oli.TestHelpers.audit_context(),
        c.first_course,
        c.first_student.id
      )

  defp pay_by_card(enrollment, course) do
    now = DateTime.truncate(DateTime.utc_now(), :second)

    unboxed(fn ->
      Repo.insert!(%Payment{
        type: :direct,
        enrollment_id: enrollment.id,
        section_id: course.id,
        amount: Money.new(100, "USD"),
        generation_date: now,
        application_date: now
      })
    end)
  end

  defp payment_ids_of(enrollment) do
    unboxed(fn ->
      Repo.all(
        from p in Payment,
          where: p.enrollment_id == ^enrollment.id,
          select: p.id,
          order_by: p.id
      )
    end)
  end

  # Runs an audited command, which commits its own transaction, and stops it just before that
  # commit: another transaction locks the audit log against inserts, so the command waits on its
  # event insert while holding every lock it took. The command finishes when the test sends
  # `:commit` to the returned task, which then returns `{:ok, result}`, as `held/1` does.
  defp held_before_audit(fun) do
    parent = self()

    task =
      Task.async(fn ->
        runner = self()

        blocker =
          Task.async(fn ->
            unboxed(fn ->
              Repo.transaction(fn ->
                Repo.query!("LOCK TABLE audit_log_events IN SHARE MODE")
                send(runner, :audit_locked)

                receive do
                  :release -> :ok
                end
              end)
            end)
          end)

        assert_receive :audit_locked, 5_000
        {command, backend_pid} = started(fun)
        await_lock_wait(backend_pid)
        send(parent, :held)

        receive do
          :commit -> :ok
        end

        send(blocker.pid, :release)
        Task.await(blocker, 5_000)
        {:ok, Task.await(command, 5_000)}
      end)

    assert_receive :held, 10_000
    task
  end

  # Runs `fun` inside a transaction that stays open, holding its locks, until the test sends
  # `:commit` to the returned task.
  defp held(fun) do
    parent = self()

    task =
      Task.async(fn ->
        unboxed(fn ->
          Repo.transaction(fn ->
            result = fun.()
            send(parent, :held)

            receive do
              :commit -> result
            end
          end)
        end)
      end)

    assert_receive :held, 5_000
    task
  end

  defp started(fun) do
    parent = self()

    task =
      Task.async(fn ->
        unboxed(fn ->
          %{rows: [[backend_pid]]} = Repo.query!("SELECT pg_backend_pid()")
          send(parent, {:backend, backend_pid})
          fun.()
        end)
      end)

    assert_receive {:backend, backend_pid}, 5_000
    {task, backend_pid}
  end

  defp reply({:replied, result}, _task), do: result
  defp reply(:waiting, task), do: Task.await(task, 5_000)

  # A second operation that finished without waiting is returned as it is, so a missing lock is
  # reported by the test's assertions rather than by a timeout here.
  defp await_lock_wait_or_reply(task, backend_pid, attempts_left \\ 500)

  defp await_lock_wait_or_reply(_task, backend_pid, 0),
    do: flunk("backend #{backend_pid} neither waited on a lock nor finished")

  defp await_lock_wait_or_reply(task, backend_pid, attempts_left) do
    case Task.yield(task, 0) do
      {:ok, result} ->
        {:replied, result}

      nil ->
        %{rows: rows} =
          unboxed(fn ->
            Repo.query!("SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [
              backend_pid
            ])
          end)

        case rows do
          [["Lock"]] ->
            :waiting

          _ ->
            Process.sleep(10)
            await_lock_wait_or_reply(task, backend_pid, attempts_left - 1)
        end
    end
  end

  defp purge_redemption_rows(marker) do
    pattern = "#{marker}-%"
    course_ids = Repo.all(from s in Section, where: like(s.slug, ^pattern), select: s.id)
    project_ids = Repo.all(from p in Project, where: like(p.slug, ^pattern), select: p.id)

    # The audited transfers and unenrollments recorded events; the audit log is append-only.
    Repo.transaction(fn ->
      Repo.query!("SET LOCAL oli.audit_log_allow_mutation = 'on'")
      Repo.delete_all(from e in LogEvent, where: e.section_id in ^course_ids)
    end)

    Repo.delete_all(from p in Payment, where: p.section_id in ^course_ids)
    Repo.delete_all(from e in Enrollment, where: e.section_id in ^course_ids)

    Repo.delete_all(
      from spp in SectionsProjectsPublications, where: spp.section_id in ^course_ids
    )

    Repo.delete_all(from u in User, where: like(u.sub, ^pattern))
    Repo.delete_all(from s in Section, where: s.id in ^course_ids)
    Repo.delete_all(from p in Publication, where: p.project_id in ^project_ids)
    Repo.delete_all(from p in Project, where: p.id in ^project_ids)
  end

  defp purge_template(slug) do
    ids = Repo.all(from s in Section, where: s.slug == ^slug, select: s.id)
    batch_ids = Repo.all(from b in PaymentCodeBatch, where: b.section_id in ^ids, select: b.id)

    Repo.delete_all(
      from p in Payment, where: p.section_id in ^ids or p.payment_code_batch_id in ^batch_ids
    )

    Repo.delete_all(from b in PaymentCodeBatch, where: b.id in ^batch_ids)
    Repo.delete_all(from s in Section, where: s.id in ^ids)
  end

  defp purge_project(slug, product_id) do
    Repo.update_all(from(s in Section, where: s.id == ^product_id), set: [base_project_id: nil])
    Repo.delete_all(from p in Project, where: p.slug == ^slug)
  end

  defp await_lock_wait(backend_pid, attempts_left \\ 500)

  defp await_lock_wait(backend_pid, 0),
    do: flunk("backend #{backend_pid} never waited on a lock")

  defp await_lock_wait(backend_pid, attempts_left) do
    %{rows: rows} =
      unboxed(fn ->
        Repo.query!("SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [backend_pid])
      end)

    case rows do
      [["Lock"]] ->
        :ok

      _ ->
        Process.sleep(10)
        await_lock_wait(backend_pid, attempts_left - 1)
    end
  end

  defp unboxed(fun), do: Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fun)
end
