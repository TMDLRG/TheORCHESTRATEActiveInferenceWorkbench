defmodule WorkbenchWeb.Regressions.Issue78RegexAttributeTest do
  # Issue #78 (`mix q` on the supported Elixir versions): Elixir 1.18 on OTP 28
  # cannot inject a compiled regex held in a module attribute into a function
  # body, so a module that does it does not compile there (master's
  # `cookbook/loader.ex` stopped the build). This guard parses every app's lib
  # and test code and fails on any module attribute whose value is or contains a
  # `~r` literal or a `Regex.compile` call; keep such regexes in a function.
  use ExUnit.Case, async: true

  @moduletag issue: 78

  @apps_dir Path.expand("../../..", __DIR__)

  test "no module attribute holds a compiled regex (#78)" do
    files = Path.wildcard(Path.join(@apps_dir, "*/{lib,test}/**/*.{ex,exs}"))
    assert length(files) > 100, "expected the umbrella's source files under #{@apps_dir}"

    offenders =
      Enum.flat_map(files, fn file ->
        {:ok, ast} = Code.string_to_quoted(File.read!(file), file: file)
        {_, found} = Macro.prewalk(ast, [], &regex_attribute/2)
        Enum.map(found, &"#{Path.relative_to(file, @apps_dir)}:#{&1}")
      end)

    assert offenders == [],
           "these module attributes hold a compiled regex, which does not compile on " <>
             "Elixir 1.18 with OTP 28; move each into a function:\n" <>
             Enum.join(Enum.sort(offenders), "\n")
  end

  # `@name value`, an attribute being set (reading one has no argument list).
  defp regex_attribute({:@, meta, [{name, _, [value]}]} = node, acc) when is_atom(name) do
    if compiles_regex?(value), do: {node, ["#{meta[:line]} @#{name}" | acc]}, else: {node, acc}
  end

  defp regex_attribute(node, acc), do: {node, acc}

  defp compiles_regex?(ast) do
    {_, found?} =
      Macro.prewalk(ast, false, fn
        {:sigil_r, _, _} = node, _ ->
          {node, true}

        {{:., _, [{:__aliases__, _, [:Regex]}, fun]}, _, _} = node, _
        when fun in [:compile, :compile!] ->
          {node, true}

        node, acc ->
          {node, acc}
      end)

    found?
  end
end
