defmodule WorkbenchWeb.MarkdownHelper do
  @moduledoc """
  Minimal in-app Markdown-to-HTML converter for the Jido knowledgebase +
  upstream guides.  Dependency-light: no Earmark in the deps, so we do
  line-oriented regex substitution covering the subset that matters for
  code documentation -- headings, lists, paragraphs, fenced code, inline
  code, bold, italic, links.

  Good enough for in-app reading; not a full CommonMark renderer.  For
  fidelity, readers can always follow the linked file on GitHub (every
  Jido page has a github.com/agentjido/jido link).
  """

  import Phoenix.HTML, only: [raw: 1, html_escape: 1]

  @spec render(String.t()) :: Phoenix.HTML.safe()
  def render(markdown) when is_binary(markdown) do
    markdown
    |> String.split(~r/\r?\n/)
    |> process_lines([], :normal, [])
    |> group_lists()
    |> Enum.join("\n")
    |> raw()
  end

  def render(_), do: raw("")

  # process_lines(lines_remaining, out_acc, state, buffer)
  #   :normal          -- streaming paragraphs/headings/lists
  #   {:code, fence}   -- inside a fenced code block; buffer holds its lines
  defp process_lines([], out, :normal, _buf), do: Enum.reverse(out)

  defp process_lines([], out, {:code, _fence}, buf) do
    Enum.reverse([close_code(buf) | out])
  end

  defp process_lines([line | rest], out, :normal, _buf) do
    cond do
      Regex.match?(~r/^```/, line) ->
        process_lines(rest, out, {:code, "```"}, [])

      table_start?(line, rest) ->
        {table, remaining} = take_table([line | rest])
        process_lines(remaining, [render_table(table) | out], :normal, [])

      Regex.match?(~r/^#+\s/, line) ->
        process_lines(rest, [render_heading(line) | out], :normal, [])

      Regex.match?(~r/^[-*]\s/, line) ->
        process_lines(rest, [render_li(line, "ul") | out], :normal, [])

      Regex.match?(~r/^\d+\.\s/, line) ->
        process_lines(rest, [render_li(line, "ol") | out], :normal, [])

      Regex.match?(~r/^>\s?/, line) ->
        body = line |> String.replace(~r/^>\s?/, "") |> inline()
        process_lines(rest, ["<blockquote>#{body}</blockquote>" | out], :normal, [])

      String.trim(line) == "---" ->
        process_lines(rest, ["<hr/>" | out], :normal, [])

      String.trim(line) == "" ->
        process_lines(rest, ["" | out], :normal, [])

      true ->
        process_lines(rest, ["<p>#{inline(line)}</p>" | out], :normal, [])
    end
  end

  defp process_lines([line | rest], out, {:code, fence}, buf) do
    if String.starts_with?(line, fence) do
      process_lines(rest, [close_code(buf) | out], :normal, [])
    else
      process_lines(rest, out, {:code, fence}, [line | buf])
    end
  end

  defp close_code(buf) do
    body = buf |> Enum.reverse() |> Enum.join("\n") |> safe()
    "<pre><code>#{body}</code></pre>"
  end

  defp render_heading(line) do
    case String.split(line, ~r/\s+/, parts: 2) do
      [hashes, rest] ->
        level = min(String.length(hashes), 6)
        "<h#{level}>#{inline(rest)}</h#{level}>"

      [only] ->
        "<p>#{safe(only)}</p>"
    end
  end

  # List items are emitted as `{:li, tag, html}` and grouped into one <ul>/<ol>
  # per run of consecutive items by `group_lists/1` (issue #121).
  defp render_li(line, tag) do
    body = line |> String.replace(~r/^[-*\d.]+\s+/, "", global: false) |> inline()
    {:li, tag, "<li>#{body}</li>"}
  end

  defp group_lists(items), do: group_lists(items, [])

  defp group_lists([], acc), do: Enum.reverse(acc)

  defp group_lists([{:li, tag, _} | _] = items, acc) do
    {run, rest} = Enum.split_while(items, &match?({:li, ^tag, _}, &1))
    html = "<#{tag}>" <> Enum.map_join(run, "", fn {:li, _, li} -> li end) <> "</#{tag}>"
    group_lists(rest, [html | acc])
  end

  defp group_lists([other | rest], acc), do: group_lists(rest, [other | acc])

  # -- tables (issue #121) ----------------------------------------------------

  # A function, not a module attribute, so it compiles on Elixir 1.18 with OTP 28 (#78).
  defp table_sep, do: ~r/^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$/

  defp table_start?(line, [sep | _]) do
    String.contains?(line, "|") and String.starts_with?(String.trim(line), "|") and
      Regex.match?(table_sep(), sep) and String.contains?(sep, "-")
  end

  defp table_start?(_line, _rest), do: false

  defp take_table([header, _sep | rest]) do
    {rows, remaining} = Enum.split_while(rest, &String.starts_with?(String.trim(&1), "|"))
    {{header, rows}, remaining}
  end

  defp render_table({header, rows}) do
    head = header |> cells() |> Enum.map_join("", &"<th>#{inline(&1)}</th>")

    body =
      Enum.map_join(rows, "", fn r ->
        "<tr>" <> Enum.map_join(cells(r), "", &"<td>#{inline(&1)}</td>") <> "</tr>"
      end)

    "<table><thead><tr>#{head}</tr></thead><tbody>#{body}</tbody></table>"
  end

  defp cells(line) do
    line
    |> String.trim()
    |> String.trim_leading("|")
    |> String.trim_trailing("|")
    |> String.split(~r/(?<!\\)\|/)
    |> Enum.map(&(&1 |> String.replace("\\|", "|") |> String.trim()))
  end

  defp inline(text) do
    text
    |> safe()
    |> String.replace(~r/`([^`]+)`/, "<code>\\1</code>")
    |> String.replace(~r/\*\*([^*]+)\*\*/, "<strong>\\1</strong>")
    |> String.replace(~r/\*([^*]+)\*/, "<em>\\1</em>")
    |> then(fn html ->
      Regex.replace(~r/\[([^\]]+)\]\(([^)]+)\)/, html, fn _all, label, href ->
        if safe_href?(href) do
          "<a href=\"#{href}\" target=\"_blank\" rel=\"noopener noreferrer\">#{label}</a>"
        else
          label
        end
      end)
    end)
  end

  # Issue #121: only http(s), mailto, fragment and relative links are rendered as
  # links. `javascript:`, `data:`, `vbscript:` ... (also with embedded
  # whitespace/control characters, which browsers strip) become plain text.
  defp safe_href?(href) do
    h = href |> String.replace(~r/[\x00-\x20\x7f]+/u, "") |> String.downcase()

    cond do
      String.starts_with?(h, ["http://", "https://", "mailto:", "/", "#", "./", "../"]) -> true
      Regex.match?(~r/^[a-z][a-z0-9+.\-]*:/, h) -> false
      true -> true
    end
  end

  defp safe(text), do: text |> html_escape() |> Phoenix.HTML.safe_to_string()
end
