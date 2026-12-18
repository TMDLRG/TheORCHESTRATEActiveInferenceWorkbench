defmodule WorkbenchWeb.Book.Chunker do
  @moduledoc """
  Pure helpers behind `mix workbench_web.chunk_book` (issues #34, #143).

  The raw book TXT is a PDF text dump. It carries page furniture (publisher
  watermark, running headers, page numbers), soft hyphens and a handful of
  C0 control characters that stand in for Greek glyphs. This module

    * locates chapter and session boundaries from **heading markers**
      (`"N.M Title"` lines) instead of hand-maintained line offsets,
    * derives each chapter's printed page range from the page markers,
    * scrubs the page furniture, and
    * refuses (raises) when an excerpt does not start at its heading or still
      contains artifacts.

  Nothing here touches the file system, so it is unit-testable on synthetic
  text. Line numbers are 1-based and inclusive throughout.
  """

  # Glyph substitutions the PDF text layer emitted as C0 control bytes.
  # 0x1F is pi (e.g. `G(pi)`), 0x1E is tau (`tau=...`). The others could not be
  # mapped to a letter with certainty (hand-drawn figure labels), so they are
  # rendered as an explicit "unreadable glyph" box instead of leaking a control
  # byte into the page.
  @glyphs %{
    "\u001F" => "π",
    "\u001E" => "τ",
    "\u001D" => "□",
    "\u001C" => "□",
    "\u0019" => "□",
    "\u0018" => "□",
    # Bullet already printed before it; drop the duplicate marker.
    "\u0007" => "",
    "\b" => ""
  }

  # Normalised (lowercase, letters/digits only) prefixes of the running page
  # headers printed at the top of recto pages.
  @running_headers ~w(
    overview thelowroad thehighroad thegenerativemodels messagepassing
    arecipefor activeinferenceindiscrete activeinferenceincontinuous
    modelbaseddata activeinferenceasaunified mathematicalbackground
    theequationsof anannotatedexample
  )

  # Front matter (the Preface) is laid out differently from a numbered chapter
  # (#34). Its pages are numbered in lowercase roman numerals and its running
  # header is the bare title on both sides: a verso page reads `\fviii`, blank,
  # `Preface`; a recto page reads `\fPreface`, blank, `ix`. Normalised like
  # @running_headers but matched whole. The title that opens the excerpt is the
  # same text, so it is told apart by position (see `opening_line?/1`).
  @front_matter_headers ~w(preface)

  @type bounds :: {pos_integer(), pos_integer()}

  @doc "Split raw text into lines (handles CRLF)."
  @spec split_lines(String.t()) :: [String.t()]
  def split_lines(text), do: String.split(text, ~r/\r?\n/)

  @doc """
  First/last 1-based line of chapter `num` inside `lines`.

  A chapter starts at its `"N.1 Introduction"` heading (the preface at its
  `Preface` title) and ends at the last page watermark before the next
  chapter's opener page, so the opener title and epigraph stay out.
  Raises if a marker cannot be found.
  """
  @spec chapter_bounds([String.t()], non_neg_integer()) :: bounds()
  def chapter_bounds(lines, num) do
    start = chapter_start(lines, num)
    limit = next_boundary(lines, num, start)
    {start, last_watermark_before(lines, limit, start) - 1}
  end

  defp chapter_start(lines, 0) do
    # "Preface" also appears in the table of contents and as a running
    # header; the body is the one followed by the author byline.
    lines
    |> Enum.with_index(1)
    |> Enum.find_value(fn {l, i} ->
      if norm(l) == "Preface" and byline_follows?(lines, i), do: i
    end) || raise "chunk_book: could not find the Preface body"
  end

  defp chapter_start(lines, num) do
    find_heading(lines, 1, "#{num}.1") ||
      raise "chunk_book: no heading line for chapter #{num} (\"#{num}.1 ...\")"
  end

  defp byline_follows?(lines, i) do
    lines |> Enum.drop(i) |> Enum.reject(&(&1 == "")) |> List.first() |> norm() == "Karl Friston"
  end

  # 1-based line where the *next* thing after chapter `num` begins.
  defp next_boundary(lines, 0, _start), do: part_one_marker(lines)

  defp next_boundary(lines, num, start) do
    find_heading(lines, start + 1, "#{num + 1}.1") ||
      appendix_marker(lines, start) ||
      raise "chunk_book: cannot find where chapter #{num} ends"
  end

  defp part_one_marker(lines) do
    Enum.find_index(lines, &(norm(&1) == "I" and String.starts_with?(&1, "\f")))
    |> then(&(&1 + 1))
  end

  defp appendix_marker(lines, start) do
    lines
    |> Enum.with_index(1)
    |> Enum.find_value(fn {l, i} ->
      if i > start and String.starts_with?(l, "\fAppendix A"), do: i
    end)
  end

  # Index (1-based) of the last "Downloaded from" watermark strictly before
  # `limit`, never earlier than `floor`.
  defp last_watermark_before(lines, limit, floor) do
    lines
    |> Enum.with_index(1)
    |> Enum.filter(fn {l, i} -> i < limit and i > floor and watermark?(l) end)
    |> List.last()
    |> case do
      {_, i} -> i
      nil -> limit
    end
  end

  @doc """
  First 1-based line at or after `from` whose text starts with the section
  number `section` (e.g. `"2.3"`) followed by a space and a capital letter.
  Returns `nil` when absent.
  """
  @spec find_heading([String.t()], pos_integer(), String.t()) :: pos_integer() | nil
  def find_heading(lines, from, section) do
    re = Regex.compile!("^" <> Regex.escape(section) <> " [A-Z]")

    lines
    |> Enum.with_index(1)
    |> Enum.find_value(fn {l, i} -> if i >= from and Regex.match?(re, norm(l)), do: i end)
  end

  @doc """
  Session bounds inside chapter `{a, b}`. `headings` is the ordered list of
  `start_heading` values (section numbers, or `"Preface"`) of every session
  of the chapter; session `k` runs to just before session `k+1`'s heading.
  """
  @spec session_bounds([String.t()], bounds(), [String.t()]) :: [bounds()]
  def session_bounds(lines, {a, b}, headings) do
    starts =
      Enum.map(headings, fn
        "Preface" ->
          a

        h ->
          find_heading(lines, a, h) ||
            raise "chunk_book: session heading #{h} not found inside lines #{a}..#{b}"
      end)

    ends = Enum.map(tl(starts) ++ [b + 1], &(&1 - 1))
    Enum.zip(starts, ends)
  end

  @doc """
  Printed page range `{first, last}` for each chapter number (1..N).

  Even pages print `\\fNN`; chapter openers are recto pages, so a chapter
  begins one page before its first even marker and ends the page before the
  next chapter's opener (the last chapter ends on the page after its last even
  marker).
  """
  @spec page_ranges([String.t()], %{non_neg_integer() => bounds()}) :: %{
          non_neg_integer() => {pos_integer(), pos_integer()}
        }
  def page_ranges(lines, chapter_bounds) do
    nums = chapter_bounds |> Map.keys() |> Enum.filter(&(&1 >= 1)) |> Enum.sort()

    firsts =
      Map.new(nums, fn n ->
        {a, b} = Map.fetch!(chapter_bounds, n)
        {n, first_even(lines, a, b) - 1}
      end)

    Map.new(nums, fn n ->
      last =
        case Map.fetch(firsts, n + 1) do
          {:ok, nxt} ->
            nxt - 1

          :error ->
            {a, b} = Map.fetch!(chapter_bounds, n)
            last_even(lines, a, b) + 1
        end

      {n, {Map.fetch!(firsts, n), last}}
    end)
  end

  defp even_markers(lines, a, b) do
    lines
    |> Enum.slice((a - 1)..(b - 1)//1)
    |> Enum.flat_map(fn l ->
      case Regex.run(~r/^\f(\d{1,3})\s*$/, l) do
        [_, n] -> [String.to_integer(n)]
        _ -> []
      end
    end)
    |> Enum.filter(&(rem(&1, 2) == 0))
  end

  defp first_even(lines, a, b), do: lines |> even_markers(a, b) |> List.first()
  defp last_even(lines, a, b), do: lines |> even_markers(a, b) |> List.last()

  @doc """
  Remove page furniture, soft hyphens and control characters from an excerpt.

  Keeps section headings, equation numbers and `Figure N.M` mentions.
  """
  @spec clean(String.t()) :: String.t()
  def clean(text) do
    text
    |> split_lines()
    |> scrub_page_furniture([], nil)
    |> Enum.join("\n")
    |> replace_glyphs()
    |> join_soft_hyphens()
    |> String.replace("​", "")
    |> String.replace("\f", "")
    |> String.replace(~r/[ \t]+\n/, "\n")
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
  end

  # Drops watermark lines, bare page numbers, `Chapter N` and recto running
  # headers (with the page number printed under them). `last_even` is the last
  # even-page marker (`\fNN`) seen, so the recto page under a running header is
  # known to be `last_even + 1`. Front-matter pages: the title under a roman
  # verso marker goes, and so does a `\f<title>` recto header with the roman
  # number under it, unless that line opens the excerpt (then it is the title).
  defp scrub_page_furniture([], acc, _last_even), do: Enum.reverse(acc)

  defp scrub_page_furniture([line | rest], acc, last_even) do
    plain = norm(line)

    cond do
      watermark?(line) ->
        scrub_page_furniture(rest, acc, last_even)

      Regex.match?(~r/^\f?(\d{1,3}|[ivxlc]+|[IVXLC]+)$/, String.trim(line)) and
          String.starts_with?(line, "\f") ->
        rest =
          if roman_numeral?(line),
            do: drop_after_blanks(rest, &front_matter_header?/1),
            else: rest

        scrub_page_furniture(rest, acc, even_page(line) || last_even)

      Regex.match?(~r/^Chapter\s+\d+$/, plain) ->
        scrub_page_furniture(rest, acc, last_even)

      String.starts_with?(line, "\f") and front_matter_header?(line) and not opening_line?(acc) ->
        scrub_page_furniture(drop_after_blanks(rest, &roman_numeral?/1), acc, last_even)

      String.starts_with?(line, "\f") and running_header?(plain) ->
        recto = if last_even, do: last_even + 1
        scrub_page_furniture(drop_page_number(rest, recto), acc, last_even)

      true ->
        scrub_page_furniture(rest, [line | acc], last_even)
    end
  end

  defp even_page(line) do
    case Regex.run(~r/^\f(\d{1,3})\s*$/, line) do
      [_, n] -> String.to_integer(n)
      _ -> nil
    end
  end

  defp running_header?(plain) do
    key = header_key(plain)
    Enum.any?(@running_headers, &String.starts_with?(key, &1))
  end

  defp front_matter_header?(line), do: header_key(norm(line)) in @front_matter_headers

  defp header_key(plain), do: plain |> String.downcase() |> String.replace(~r/[^a-z0-9]/, "")

  # A lowercase roman numeral alone on its line: a front-matter page number.
  defp roman_numeral?(line), do: Regex.match?(~r/^[ivxlc]+$/, String.trim(line))

  # True until some text has been kept: the next line opens the excerpt. An
  # excerpt starts at its heading (`verify!/3` insists), so a front-matter title
  # met here is the heading, not a running header.
  defp opening_line?(acc), do: Enum.all?(acc, &(String.trim(&1) == ""))

  # Skip blank lines, then drop the next line if `furniture?` accepts it.
  defp drop_after_blanks(rest, furniture?) do
    {blanks, tail} = Enum.split_while(rest, &(String.trim(&1) == ""))

    case tail do
      [line | more] -> if furniture?.(line), do: blanks ++ more, else: rest
      [] -> rest
    end
  end

  # The number printed under a recto running header. Usually it is the first
  # non-blank line after the header; on some pages a list bullet or figure labels
  # come first (#34: pages 11, 23 and 181 were left in the text). When the page is
  # known, drop the first line on the same page (before the next watermark) that is
  # exactly that number; otherwise skip blank lines and drop one bare number.
  defp drop_page_number(rest, recto) when is_integer(recto) do
    target = Integer.to_string(recto)
    {page, after_page} = Enum.split_while(rest, &(not watermark?(&1)))

    case Enum.find_index(page, &(String.trim(&1) == target)) do
      nil -> drop_page_number(rest, nil)
      i -> List.delete_at(page, i) ++ after_page
    end
  end

  defp drop_page_number(rest, nil),
    do: drop_after_blanks(rest, &Regex.match?(~r/^\d{1,3}$/, String.trim(&1)))

  defp watermark?(line), do: String.contains?(line, "Downloaded from http")

  defp replace_glyphs(text) do
    Enum.reduce(@glyphs, text, fn {from, to}, acc -> String.replace(acc, from, to) end)
  end

  # Soft hyphens (U+00AD) mark PDF hyphenation points. Join words split over
  # a line end, drop the stray space the PDF left after one, then delete the rest.
  defp join_soft_hyphens(text) do
    text
    |> String.replace(~r/(?<=\p{L})\x{00AD}[ \t]*\n(?=\p{Ll})/u, "")
    |> String.replace(~r/(?<=\p{L})\x{00AD} (?=\p{Ll})/u, "")
    |> String.replace("­", "")
  end

  @doc """
  Raise unless `text` is a clean excerpt that begins with `heading`
  (`"Preface"` or a section number such as `"2.3"`).
  """
  @spec verify!(String.t(), String.t(), String.t()) :: :ok
  def verify!(text, heading, label) do
    first = text |> String.split("\n", parts: 2) |> hd()

    unless first == heading or String.starts_with?(first, heading <> " ") do
      raise "chunk_book: #{label} must start with heading #{inspect(heading)}, " <>
              "but its first line is #{inspect(String.slice(first, 0, 80))}"
    end

    case artifacts(text) do
      [] -> :ok
      found -> raise "chunk_book: #{label} still contains artifacts: #{Enum.join(found, ", ")}"
    end
  end

  @doc "List the PDF artifacts still present in `text` (empty when clean)."
  @spec artifacts(String.t()) :: [String.t()]
  def artifacts(text) do
    [
      {"watermark", String.contains?(text, "Downloaded from")},
      {"soft hyphen", String.contains?(text, "­")},
      {"C0 control character", Regex.match?(~r/[\x00-\x08\x0B-\x1F]/, text)},
      {"form feed", String.contains?(text, "\f")},
      {"running header", running_header_left?(text)}
    ]
    |> Enum.filter(&elem(&1, 1))
    |> Enum.map(&elem(&1, 0))
  end

  # A `Chapter N` line anywhere, or the front-matter title again below the
  # heading line (#34: the Preface kept its running header).
  defp running_header_left?(text) do
    [_heading | body] = lines = String.split(text, "\n")

    Enum.any?(lines, &Regex.match?(~r/^Chapter\s+\d+$/, String.trim(&1))) or
      Enum.any?(body, &front_matter_header?/1)
  end

  # Line text for marker matching: soft hyphens and the leading form feed off.
  defp norm(line),
    do: line |> String.replace("­", "") |> String.trim_leading("\f") |> String.trim()
end
