defmodule Mutatio.Sampler do
  @moduledoc false

  @doc """
  Keeps a deterministic subset of the sites of a literal table.
  """
  @spec sample([term()], term(), integer()) :: [term()]
  def sample(sites, :all, _seed), do: sites
  def sample(_sites, :none, _seed), do: []
  def sample(sites, :sample, seed), do: sample(sites, [above: 32, size: 16], seed)

  def sample(sites, opts, seed) when is_list(opts) do
    (length(sites) > Keyword.get(opts, :above, 32))
    |> subset(sites, Keyword.get(opts, :size, 16), seed)
  end

  defp subset(false, sites, _size, _seed), do: sites

  defp subset(true, sites, size, seed) do
    sites
    |> Enum.with_index()
    |> Enum.sort_by(fn {_site, index} -> {:erlang.phash2({seed, index}), index} end)
    |> Enum.take(size)
    |> Enum.sort_by(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end
end
