defmodule OliWeb.Plugs.RedirectByAttemptStateTest do
  use OliWeb.ConnCase, async: true

  import Oli.Factory
  import Oli.TestHelpers

  alias Ecto.Changeset
  alias Oli.Repo
  alias OliWeb.Plugs.RedirectByAttemptState

  # Helper function to assert redirect to path
  defp assert_redirected_to_path(conn, expected_path) do
    assert redirected_to(conn) == expected_path
  end

  # Helper function to prepare conn for testing
  defp prepare_conn(conn, section, revision, opts \\ %{}) do
    conn
    |> assign(:section, section)
    |> assign(:page_revision, revision)
    |> assign(:already_been_redirected?, Map.get(opts, :already_redirected, false))
    |> Map.put(
      :params,
      %{
        "section_slug" => section.slug,
        "revision_slug" => revision.slug
      }
      |> Map.merge(Map.get(opts, :extra_params, %{}))
    )
    |> Map.put(
      :request_path,
      Map.get(opts, :request_path, "/sections/#{section.slug}/page/#{revision.slug}")
    )
    |> Map.put(:query_string, Map.get(opts, :query_string, ""))
  end

  setup do
    {:ok, section_data} = section_with_assessment(%{})
    section_map = Enum.into(section_data, %{})
    user = insert(:user)

    conn =
      build_conn()
      |> Phoenix.ConnTest.init_test_session(%{})
      |> fetch_session()
      |> assign(:current_user, user)

    {:ok, Map.merge(section_map, %{conn: conn, user: user})}
  end

  describe "call/2 for unresolved pages" do
    test "does not raise when the revision slug cannot be resolved", %{
      conn: conn,
      section: section
    } do
      conn =
        conn
        |> assign(:section, section)
        |> Map.put(:params, %{
          "section_slug" => section.slug,
          "revision_slug" => "missing-page"
        })
        |> Map.put(:request_path, "/sections/#{section.slug}/lesson/missing-page")
        |> Map.put(:query_string, "")

      result_conn = RedirectByAttemptState.call(conn, [])

      refute result_conn.status in [301, 302]
      refute result_conn.halted
    end
  end

  describe "call/2 for graded pages" do
    # Test: {:graded, :adaptive_chromeless, _, true} -> ensure_path(conn, :review, :adaptive)
    test "redirects graded adaptive chromeless to adaptive review when review path", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      # Update the existing page_revision to be graded adaptive chromeless
      page_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => false
        }
      })
      |> Repo.update!()

      conn =
        prepare_conn(conn, section, page_revision, %{
          extra_params: %{
            "attempt_guid" => "test-attempt"
          }
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/adaptive_lesson/#{page_revision.slug}/attempt/test-attempt/review"
      )
    end

    # Test: {:graded, :not_adaptive, _, true} -> ensure_path(conn, :review, :not_adaptive)
    test "redirects graded not adaptive to review when review path", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision
    } do
      # Update the existing page_2_revision to be graded (not adaptive)
      page_2_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      conn =
        prepare_conn(conn, section, page_2_revision, %{
          extra_params: %{
            "attempt_guid" => "test-attempt"
          }
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/lesson/#{page_2_revision.slug}/attempt/test-attempt/review"
      )
    end

    # Test: {:graded, _, nil, false} -> ensure_path(conn, :prologue)
    test "redirects graded adaptive chromeless to prologue when no attempt", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      # Update the existing page_revision to have displayApplicationChrome: false
      page_revision
      |> Changeset.change(%{
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => false
        }
      })
      |> Repo.update!()

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/prologue/#{page_revision.slug}?"
      )
    end

    # Test: {:graded, _, %ResourceAttempt{lifecycle_state: state}, false} when state in [:submitted, :evaluated] -> ensure_path(conn, :prologue)
    test "redirects graded to prologue when submitted attempt", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      user: user
    } do
      # Update the existing page_revision to be graded
      page_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => true
        }
      })
      |> Repo.update!()

      # Create a resource access for the user and section
      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_revision.resource
        })

      # Create a resource attempt with submitted state
      _resource_attempt =
        insert(:resource_attempt, %{
          lifecycle_state: :submitted,
          revision: page_revision,
          resource_access: resource_access
        })

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/prologue/#{page_revision.slug}?"
      )
    end

    # Test: {:graded, :not_adaptive, %ResourceAttempt{lifecycle_state: :active}, false} -> ensure_path(conn, :lesson)
    test "redirects graded not adaptive to lesson when active attempt", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision,
      user: user
    } do
      # Update the existing page_2_revision to be graded not adaptive
      page_2_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      # Create a resource access for the user and section
      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_2_revision.resource
        })

      # Create a resource attempt with active state
      resource_attempt =
        insert(:resource_attempt, %{
          lifecycle_state: :active,
          revision: page_2_revision,
          resource_access: resource_access
        })

      # Debug: verify the lifecycle_state was set correctly
      assert resource_attempt.lifecycle_state == :active

      conn = prepare_conn(conn, section, page_2_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/lesson/#{page_2_revision.slug}?"
      )
    end

    test "redirects preview graded pages to preview lessons", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision
    } do
      page_2_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      conn =
        prepare_conn(conn, section, page_2_revision, %{
          request_path: "/sections/#{section.slug}/instructor/page/#{page_2_revision.slug}",
          query_string: "request_path=%2Fsections%2F#{section.slug}%2Finstructor%2Flearn"
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/instructor/lesson/#{page_2_revision.slug}?request_path=%2Fsections%2F#{section.slug}%2Finstructor%2Flearn"
      )
    end

    test "redirects preview active attempts to preview lessons", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision,
      user: user
    } do
      page_2_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_2_revision.resource
        })

      insert(:resource_attempt, %{
        lifecycle_state: :active,
        revision: page_2_revision,
        resource_access: resource_access
      })

      conn =
        prepare_conn(conn, section, page_2_revision, %{
          request_path: "/sections/#{section.slug}/instructor/page/#{page_2_revision.slug}",
          query_string: "request_path=%2Fsections%2F#{section.slug}%2Finstructor%2Flearn"
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/instructor/lesson/#{page_2_revision.slug}?request_path=%2Fsections%2F#{section.slug}%2Finstructor%2Flearn"
      )
    end

    test "redirects instructor preview active attempts to preview lesson routes", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision,
      user: user
    } do
      page_2_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_2_revision.resource
        })

      insert(:resource_attempt, %{
        lifecycle_state: :active,
        revision: page_2_revision,
        resource_access: resource_access
      })

      conn =
        prepare_conn(conn, section, page_2_revision, %{
          request_path: "/sections/#{section.slug}/instructor/page/#{page_2_revision.slug}",
          query_string:
            "return_to=%2Fsections%2F#{section.slug}%2Finstructor_dashboard%2Foverview%2Fcourse_content"
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/instructor/lesson/#{page_2_revision.slug}?return_to=%2Fsections%2F#{section.slug}%2Finstructor_dashboard%2Foverview%2Fcourse_content"
      )
    end

    test "redirects graded not adaptive expired active attempt to lesson for finalization", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision,
      user: user
    } do
      page_2_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      section_resource =
        Repo.get_by!(Oli.Delivery.Sections.SectionResource,
          section_id: section.id,
          resource_id: page_2_revision.resource_id
        )

      section_resource
      |> Changeset.change(%{
        end_date: DateTime.utc_now() |> DateTime.add(-5, :minute) |> DateTime.truncate(:second),
        scheduling_type: :due_by,
        late_submit: :disallow
      })
      |> Repo.update!()

      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_2_revision.resource
        })

      insert(:resource_attempt, %{
        lifecycle_state: :active,
        revision: page_2_revision,
        resource_access: resource_access,
        inserted_at:
          DateTime.utc_now() |> DateTime.add(-10, :minute) |> DateTime.truncate(:second)
      })

      conn = prepare_conn(conn, section, page_2_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/lesson/#{page_2_revision.slug}?"
      )
    end

    # Test: {:graded, :adaptive_chromeless, %ResourceAttempt{lifecycle_state: :active}, false} -> ensure_path(conn, :adaptive_lesson)
    test "redirects graded adaptive chromeless to adaptive lesson when active attempt", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      user: user
    } do
      # Update the existing page_revision to be graded adaptive chromeless
      page_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => false
        }
      })
      |> Repo.update!()

      # Create a resource access for the user and section
      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_revision.resource
        })

      # Create a resource attempt with active state
      resource_attempt =
        insert(:resource_attempt, %{
          lifecycle_state: :active,
          revision: page_revision,
          resource_access: resource_access
        })

      # Debug: verify the lifecycle_state was set correctly
      assert resource_attempt.lifecycle_state == :active

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/adaptive_lesson/#{page_revision.slug}"
      )
    end

    # Test: {:graded, :adaptive_with_chrome, _, true} -> ensure_path(conn, :review, :not_adaptive)
    test "redirects graded adaptive with chrome to review when review path", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      # Update the existing page_revision to be graded adaptive with chrome
      page_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => true
        }
      })
      |> Repo.update!()

      conn =
        prepare_conn(conn, section, page_revision, %{
          extra_params: %{
            "attempt_guid" => "test-attempt"
          }
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/lesson/#{page_revision.slug}/attempt/test-attempt/review"
      )
    end

    # Test: {:graded, :adaptive_with_chrome, nil, false} -> ensure_path(conn, :prologue)
    test "redirects graded adaptive with chrome to prologue when no attempt", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      # Update the existing page_revision to be graded adaptive with chrome
      page_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => true
        }
      })
      |> Repo.update!()

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/prologue/#{page_revision.slug}?"
      )
    end

    # Test: {:graded, :adaptive_with_chrome, %ResourceAttempt{lifecycle_state: :active}, false} -> ensure_path(conn, :lesson)
    test "redirects graded adaptive with chrome to lesson when active attempt", %{
      conn: conn,
      section: section,
      page_revision: page_revision,
      user: user
    } do
      # Update the existing page_revision to be graded adaptive with chrome
      page_revision
      |> Changeset.change(%{
        graded: true,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => true
        }
      })
      |> Repo.update!()

      # Create a resource access for the user and section
      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_revision.resource
        })

      # Create a resource attempt with active state
      resource_attempt =
        insert(:resource_attempt, %{
          lifecycle_state: :active,
          revision: page_revision,
          resource_access: resource_access
        })

      # Debug: verify the lifecycle_state was set correctly
      assert resource_attempt.lifecycle_state == :active

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/lesson/#{page_revision.slug}?"
      )
    end
  end

  describe "call/2 for practice pages" do
    # Test: {:practice, :not_adaptive, _, false} -> ensure_path(conn, :lesson)
    test "redirects practice not adaptive to lesson when not review path", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision
    } do
      # Update the existing page_2_revision to be practice not adaptive
      page_2_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      conn = prepare_conn(conn, section, page_2_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/lesson/#{page_2_revision.slug}?"
      )
    end

    test "redirects submitted practice not adaptive attempt to review when not review path", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision,
      user: user
    } do
      page_2_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_2_revision.resource
        })

      resource_attempt =
        insert(:resource_attempt, %{
          lifecycle_state: :submitted,
          revision: page_2_revision,
          resource_access: resource_access
        })

      conn = prepare_conn(conn, section, page_2_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/lesson/#{page_2_revision.slug}/attempt/#{resource_attempt.attempt_guid}/review"
      )
    end

    # Test: {:practice, :not_adaptive, _, true} -> ensure_path(conn, :review, :not_adaptive)
    test "redirects practice not adaptive to review when review path", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision
    } do
      # Update the existing page_2_revision to be practice not adaptive
      page_2_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => false
        }
      })
      |> Repo.update!()

      conn =
        prepare_conn(conn, section, page_2_revision, %{
          extra_params: %{
            "attempt_guid" => "test-attempt"
          }
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/lesson/#{page_2_revision.slug}/attempt/test-attempt/review"
      )
    end

    # Test: {:practice, :adaptive_chromeless, _, false} -> ensure_path(conn, :adaptive_lesson)
    test "redirects practice adaptive chromeless to adaptive lesson when not review path", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      # Update the existing page_revision to be practice (not graded) with adaptive delivery
      page_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => false
        }
      })
      |> Repo.update!()

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/adaptive_lesson/#{page_revision.slug}"
      )
    end

    test "hands the preview Return off through the session when redirecting to an adaptive lesson",
         %{conn: conn, section: section, page_revision: page_revision} do
      page_revision
      |> Changeset.change(%{
        graded: false,
        content: %{"advancedDelivery" => true, "displayApplicationChrome" => false}
      })
      |> Repo.update!()

      return_to = "/sections/#{section.slug}/manage"

      result_conn =
        conn
        |> prepare_conn(section, page_revision, %{extra_params: %{"return_to" => return_to}})
        |> RedirectByAttemptState.call([])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/adaptive_lesson/#{page_revision.slug}"
      )

      assert get_session(result_conn, :preview_return_to) == %{
               "revision" => page_revision.slug,
               "path" => return_to
             }
    end

    test "does not hand off an unsafe preview Return and clears the previous one",
         %{conn: conn, section: section, page_revision: page_revision} do
      page_revision
      |> Changeset.change(%{
        graded: false,
        content: %{"advancedDelivery" => true, "displayApplicationChrome" => false}
      })
      |> Repo.update!()

      result_conn =
        conn
        |> Plug.Test.init_test_session(%{
          preview_return_to: %{
            "revision" => page_revision.slug,
            "path" => "/sections/#{section.slug}/manage"
          }
        })
        |> prepare_conn(section, page_revision, %{
          extra_params: %{"return_to" => "https://evil.example.com"}
        })
        |> RedirectByAttemptState.call([])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/adaptive_lesson/#{page_revision.slug}"
      )

      assert get_session(result_conn, :preview_return_to) == nil

      # A section path long enough to bloat the cookie session is dropped as well.
      oversized_return_to = "/sections/#{section.slug}/manage?" <> String.duplicate("a", 600)

      oversized_conn =
        build_conn()
        |> Plug.Test.init_test_session(%{})
        |> prepare_conn(section, page_revision, %{
          extra_params: %{"return_to" => oversized_return_to}
        })
        |> RedirectByAttemptState.call([])

      assert get_session(oversized_conn, :preview_return_to) == nil
    end

    test "redirects submitted practice adaptive chromeless attempt to adaptive review when not review path",
         %{
           conn: conn,
           section: section,
           page_revision: page_revision,
           user: user
         } do
      page_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => false
        }
      })
      |> Repo.update!()

      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_revision.resource
        })

      resource_attempt =
        insert(:resource_attempt, %{
          lifecycle_state: :submitted,
          revision: page_revision,
          resource_access: resource_access
        })

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/adaptive_lesson/#{page_revision.slug}/attempt/#{resource_attempt.attempt_guid}/review"
      )
    end

    # Test: {:practice, :adaptive_chromeless, _, true} -> ensure_path(conn, :review, :adaptive)
    test "redirects practice adaptive chromeless to adaptive review when review path", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision
    } do
      # Update the existing page_2_revision to be practice (not graded) with adaptive delivery
      page_2_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => false
        }
      })
      |> Repo.update!()

      conn =
        prepare_conn(conn, section, page_2_revision, %{
          extra_params: %{
            "attempt_guid" => "test-attempt"
          }
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/adaptive_lesson/#{page_2_revision.slug}/attempt/test-attempt/review"
      )
    end

    # Test: {:practice, :adaptive_with_chrome, _, false} -> ensure_path(conn, :lesson)
    test "redirects practice adaptive with chrome to lesson when not review path", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      # Update the existing page_revision to be practice adaptive with chrome
      page_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => true
        }
      })
      |> Repo.update!()

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        "/sections/#{section.slug}/lesson/#{page_revision.slug}?"
      )
    end

    test "redirects submitted practice adaptive with chrome attempt to review when not review path",
         %{
           conn: conn,
           section: section,
           page_revision: page_revision,
           user: user
         } do
      page_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => true
        }
      })
      |> Repo.update!()

      resource_access =
        insert(:resource_access, %{
          user: user,
          section: section,
          resource: page_revision.resource
        })

      resource_attempt =
        insert(:resource_attempt, %{
          lifecycle_state: :submitted,
          revision: page_revision,
          resource_access: resource_access
        })

      conn = prepare_conn(conn, section, page_revision)

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/lesson/#{page_revision.slug}/attempt/#{resource_attempt.attempt_guid}/review"
      )
    end

    # Test: {:practice, :adaptive_with_chrome, _, true} -> ensure_path(conn, :review, :not_adaptive)
    test "redirects practice adaptive with chrome to review when review path", %{
      conn: conn,
      section: section,
      page_revision: page_revision
    } do
      # Update the existing page_revision to be practice adaptive with chrome
      page_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => true
        }
      })
      |> Repo.update!()

      conn =
        prepare_conn(conn, section, page_revision, %{
          extra_params: %{
            "attempt_guid" => "test-attempt"
          }
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      assert_redirected_to_path(
        result_conn,
        ~p"/sections/#{section.slug}/lesson/#{page_revision.slug}/attempt/test-attempt/review"
      )
    end

    # Test: already_been_redirected?(conn) == true -> conn (no redirect)
    test "does not redirect when already been redirected", %{
      conn: conn,
      section: section,
      page_2_revision: page_2_revision
    } do
      # Update the existing page_2_revision to be practice (not graded) with adaptive delivery
      page_2_revision
      |> Changeset.change(%{
        graded: false,
        content: %{
          "advancedDelivery" => true,
          "displayApplicationChrome" => false
        }
      })
      |> Repo.update!()

      conn =
        prepare_conn(conn, section, page_2_revision, %{
          already_redirected: true
        })

      result_conn = RedirectByAttemptState.call(conn, [])

      refute result_conn.halted
      refute result_conn.status == 302
    end
  end
end
