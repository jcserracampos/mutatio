defmodule Mutatio.Footprint do
  @moduledoc false
  # Finds the source lines a mutant touches by descending to the smallest
  # subtree in which the original and the mutated code differ.

  alias Mutatio.{AST, Mutant}

  @spec lines(Mutant.t(), Macro.t()) :: {pos_integer(), pos_integer()}
  def lines(%Mutant{line: line, edits: [{path, replacement}]}, ast),
    do: ast |> AST.fetch(path) |> localize(AST.normalize(replacement)) |> extent(line)

  def lines(%Mutant{line: line}, _ast), do: {line, line}

  defp localize(node, new), do: descend(node, AST.normalize(node), new)

  defp descend(node, {_form, [], [old_a, old_b]}, new)
       when is_tuple(node) and (new == old_a or new == old_b),
       do: dropped(node, new == old_a)

  defp descend({_form, _meta, args} = node, {form, [], old}, {new_form, [], new})
       when is_list(args) and is_list(old) and is_list(new) and length(args) == length(old) do
    within(node, same_head?(form, new_form), args, old, new)
  end

  defp descend({left, right} = node, {old_left, old_right}, {new_left, new_right}),
    do: within(node, true, [left, right], [old_left, old_right], [new_left, new_right])

  defp descend(node, old, new)
       when is_list(node) and is_list(old) and is_list(new) and length(node) == length(old),
       do: within(node, true, node, old, new)

  defp descend(node, _old, _new), do: node

  defp dropped({_form, _meta, [_kept, gone]}, true), do: gone
  defp dropped({_form, _meta, [gone, _kept]}, false), do: gone

  # Swapping an operator affects the whole expression. Replacing a called
  # function alongside an argument is treated the same way.
  defp same_head?(form, form), do: true
  defp same_head?(_form, _new_form), do: false

  defp within(node, false, _children, _old, _new), do: node

  defp within(node, true, children, old, new) when length(old) == length(new),
    do: [children, old, new] |> Enum.zip_with(&List.to_tuple/1) |> differing(node)

  defp within(node, true, children, old, new) when length(old) == length(new) + 1,
    do: Enum.at(children, common(old, new)) |> present(node)

  defp within(node, true, _children, _old, _new), do: node

  defp present(nil, node), do: node
  defp present(child, _node), do: child

  defp common(old, new),
    do: old |> Enum.zip(new) |> Enum.take_while(fn {a, b} -> a == b end) |> length()

  defp differing(triples, node),
    do: triples |> Enum.reject(fn {_child, old, new} -> old == new end) |> single(node)

  defp single([{child, old, new}], _node), do: descend(child, old, new)
  defp single(_many, node), do: node

  defp extent(node, fallback), do: node |> collect([]) |> bounds(fallback)

  defp bounds([], line), do: {line, line}
  defp bounds(found, _line), do: Enum.min_max(found)

  defp collect({form, meta, args}, acc) when is_list(meta),
    do: args |> collect(collect(form, meta_line(Keyword.get(meta, :line), acc)))

  defp collect({left, right}, acc), do: collect(right, collect(left, acc))
  defp collect(list, acc) when is_list(list), do: Enum.reduce(list, acc, &collect/2)
  defp collect(_other, acc), do: acc

  defp meta_line(line, acc) when is_integer(line) and line > 0, do: [line | acc]
  defp meta_line(_line, acc), do: acc
end
