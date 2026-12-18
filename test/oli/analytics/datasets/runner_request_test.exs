defmodule Oli.Analytics.Datasets.RunnerRequestTest do
  use ExUnit.Case, async: true

  alias Oli.Analytics.Datasets.{DatasetJob, JobShortcuts, RunnerRequest}

  @request_id "47dbdc41-182f-4518-aa42-adbccc0cde1f"
  @settings %{source_bucket: "source", results_bucket: "results", chunk_ceiling: 5000}

  test "enforces Runner list bounds for IDs and event subtypes" do
    oversized = Enum.to_list(1..1001)

    for {field, runner_field} <- [
          {:section_ids, "section_ids"},
          {:ignored_student_ids, "ignored_student_ids"},
          {:page_ids, "page_ids"}
        ] do
      assert {:error, reason} =
               RunnerRequest.build(job([{field, oversized}]), @request_id, @settings)

      assert reason =~ "Runner #{runner_field}"
    end

    assert {:error, reason} =
             RunnerRequest.build(
               job(event_sub_types: List.duplicate("played", 33)),
               @request_id,
               @settings
             )

    assert reason =~ "32 event subtypes"
    assert {:error, reason} = RunnerRequest.build(job(page_ids: [0]), @request_id, @settings)
    assert reason =~ "page_ids"
  end

  test "checks the encoded request against the Runner HTTP body limit" do
    assert {:error, "Runner request exceeds 65536 bytes"} =
             RunnerRequest.build(
               job(event_sub_types: [String.duplicate("x", 65_536)]),
               @request_id,
               @settings
             )
  end

  defp job(overrides) do
    {type, config} = JobShortcuts.configure(:video, [1])

    %DatasetJob{
      configuration: struct!(config, overrides),
      job_id: Ecto.UUID.generate(),
      project_id: 2,
      job_type: type
    }
  end
end
