defmodule Mutatio.Report.JSON do
  @moduledoc "Renders a report as JSON."

  alias Mutatio.Report

  @spec render(Report.t()) :: iodata()
  def render(report), do: [report |> Report.to_map() |> JSON.encode_to_iodata!(), "\n"]
end
