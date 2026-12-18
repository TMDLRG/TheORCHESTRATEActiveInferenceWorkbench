defmodule WorkbenchWeb.Regressions.Issue34143BookChunkingTest do
  @moduledoc """
  #34: chapter/session excerpts were misaligned with their headings and kept
  PDF artifacts. #143: C0 controls / glyph substitutions and contradicting
  chapter page ranges.

  The committed excerpts are the contract (the raw book TXT is gitignored and
  absent in CI), so these tests read `priv/book/**` directly and check them
  against the catalogue and `priv/book/manifest.json`.
  """
  use ExUnit.Case, async: true

  @moduletag issue: [34, 143]

  alias WorkbenchWeb.Book.{Chapters, Chunker, Sessions}

  @root Path.expand("../../priv/book", __DIR__)
  @public Path.expand("../../priv/static/book/chapters", __DIR__)

  defp chapter_file(%{num: 0}), do: "preface.txt"
  defp chapter_file(%{num: n}), do: "ch#{String.pad_leading(Integer.to_string(n), 2, "0")}.txt"

  defp session_file(s), do: "#{Chapters.get(s.chapter).slug}__#{s.slug}.txt"

  defp all_files do
    chapter_files = Enum.map(Chapters.all(), &Path.join([@root, "chapters", chapter_file(&1)]))
    public_files = Enum.map(Chapters.all(), &Path.join(@public, chapter_file(&1)))
    session_files = Enum.map(Sessions.all(), &Path.join([@root, "sessions", session_file(&1)]))
    chapter_files ++ public_files ++ session_files
  end

  # Every tracked extract with the chapter it belongs to: each chapter file, its
  # served copy, and each session file.
  defp extracts do
    chapter_extracts =
      for ch <- Chapters.all(),
          f <- [
            Path.join([@root, "chapters", chapter_file(ch)]),
            Path.join(@public, chapter_file(ch))
          ],
          do: {f, ch}

    session_extracts =
      for s <- Sessions.all(),
          do: {Path.join([@root, "sessions", session_file(s)]), Chapters.get(s.chapter)}

    chapter_extracts ++ session_extracts
  end

  # Front matter (the Preface): its title is its heading and its running header, and
  # its pages are numbered in roman numerals.
  defp front_matter?(ch), do: ch.part == :preface

  defp trimmed_lines(path),
    do: path |> File.read!() |> String.split(~r/\r?\n/) |> Enum.map(&String.trim/1)

  defp rel(path), do: Path.relative_to(path, Path.expand("../../priv", __DIR__))

  # `inspect([66])` would print a charlist.
  defp line_numbers(list), do: inspect(list, charlists: :as_lists)

  describe "committed excerpts carry no PDF artifacts" do
    test "no publisher watermark, form feed, soft hyphen or C0 control character" do
      for f <- all_files() do
        text = File.read!(f)
        name = Path.basename(f)
        refute text =~ "Downloaded from", "#{name}: publisher watermark"
        refute text =~ "\f", "#{name}: form feed"
        refute text =~ "­", "#{name}: soft hyphen"
        refute Regex.match?(~r/[\x00-\x08\x0B\x0C\x0E-\x1F]/, text), "#{name}: C0 control char"
      end
    end

    # A numbered chapter prints `Chapter N` at the top of verso pages and its title
    # at the top of recto pages; the Preface prints its title on both. A bare chapter
    # title is text in one place only: line 1 of a Preface extract, which is that
    # extract's own heading. #34 leftover: the Preface kept two headers further down,
    # because this test named three titles and the chunker's header list had no
    # entry for the Preface.
    test "no running header line in any chapter or session extract, Preface included" do
      titles = Enum.map(Chapters.all(), &String.downcase(&1.title))
      assert "preface" in titles

      for {f, ch} <- extracts() do
        lines = trimmed_lines(f)

        verso = for {l, i} <- Enum.with_index(lines, 1), Regex.match?(~r/^Chapter \d+$/, l), do: i

        assert verso == [],
               "#{rel(f)}: `Chapter N` running header on line(s) #{line_numbers(verso)}"

        title_lines =
          for {l, i} <- Enum.with_index(lines, 1),
              String.downcase(l) in titles,
              not (i == 1 and front_matter?(ch)),
              do: i

        assert title_lines == [],
               "#{rel(f)}: chapter-title running header on line(s) #{line_numbers(title_lines)}"
      end
    end

    # #34 leftover: front matter is paginated in roman numerals and the Preface kept a
    # bare one. Only front-matter extracts are checked for roman numerals. In the
    # numbered chapters a bare `x`, `v` or `i` is an equation symbol or a figure label,
    # never a page number; their (arabic) page numbers are covered by "no printed page
    # number is left in a chapter" below, and their sessions by the slice test.
    test "no roman-numeral page-number line in a front-matter extract" do
      checked =
        for {f, ch} <- extracts(), front_matter?(ch) do
          left =
            for {l, i} <- Enum.with_index(trimmed_lines(f), 1),
                Regex.match?(~r/^[ivxlcdm]+$/i, l),
                do: i

          assert left == [], "#{rel(f)}: roman page number on line(s) #{line_numbers(left)}"
          f
        end

      # The Preface chapter file, its served copy and at least one session.
      assert length(checked) >= 3
    end

    # What lets the chapter-level checks stand for the sessions too, and what the
    # browser narrator relies on (it reads the served copy).
    test "the served copy equals its chapter file; every session is a slice of its chapter" do
      for ch <- Chapters.all() do
        source = File.read!(Path.join([@root, "chapters", chapter_file(ch)]))

        assert File.read!(Path.join(@public, chapter_file(ch))) == source,
               "static/book/chapters/#{chapter_file(ch)} differs from book/chapters"
      end

      for s <- Sessions.all() do
        chapter =
          File.read!(Path.join([@root, "chapters", chapter_file(Chapters.get(s.chapter))]))

        session = File.read!(Path.join([@root, "sessions", session_file(s)]))

        assert String.contains?(chapter, session),
               "#{session_file(s)} is not a contiguous slice of its chapter file"
      end
    end
  end

  describe "excerpts start at their heading" do
    test "every chapter excerpt starts at its N.1 heading (preface: Preface)" do
      for ch <- Chapters.all() do
        first = first_line(Path.join([@root, "chapters", chapter_file(ch)]))
        expected = if ch.num == 0, do: "Preface", else: "#{ch.num}.1 "
        assert String.starts_with?(first, expected), "ch#{ch.num} starts with #{inspect(first)}"
        assert first_line(Path.join(@public, chapter_file(ch))) == first
      end
    end

    test "every session excerpt starts at its declared start_heading" do
      for s <- Sessions.all() do
        first = first_line(Path.join([@root, "sessions", session_file(s)]))

        assert first == s.start_heading or String.starts_with?(first, s.start_heading <> " "),
               "#{s.chapter}/#{s.slug} should start at #{s.start_heading}, got #{inspect(first)}"
      end
    end

    test "a session never spills into the next chapter" do
      for s <- Sessions.all(), s.chapter < 10 do
        text = File.read!(Path.join([@root, "sessions", session_file(s)]))
        next = s.chapter + 1
        refute Regex.match?(~r/^#{next}\.1 /m, text), "#{s.slug} contains the #{next}.1 heading"
      end
    end

    test "PDF-dump glyph substitutions are repaired" do
      text = File.read!(Path.join([@root, "chapters", "ch02.txt"]))
      assert text =~ "G(π)"
      refute text =~ "G(\u001F)"
    end
  end

  describe "manifest and page ranges (#143)" do
    setup do
      {:ok, manifest: @root |> Path.join("manifest.json") |> File.read!() |> Jason.decode!()}
    end

    test "catalogue line ranges equal the ranges measured from the headings", %{manifest: m} do
      for ch <- Chapters.all() do
        assert m["chapters"][to_string(ch.num)]["txt_lines"] == Tuple.to_list(ch.txt_lines)
      end

      for s <- Sessions.all() do
        assert m["sessions"]["#{s.chapter}/#{s.slug}"]["txt_lines"] == Tuple.to_list(s.txt_lines)
      end
    end

    test "chapter page ranges equal the page markers measured in the text", %{manifest: m} do
      for ch <- Chapters.all(), ch.num > 0 do
        assert m["chapters"][to_string(ch.num)]["page_range"] == Tuple.to_list(ch.page_range)
      end
    end

    # #34 leftover: a recto page number printed after a list bullet or figure labels
    # stayed in the text (pages 11, 23 and 181). Recto pages are odd; a figure label
    # can equal a page number too, but not one that occurs once, is odd and lies in
    # the chapter's own page range. The Preface has no arabic page numbers; its roman
    # ones are checked by "no roman-numeral page-number line in a front-matter extract".
    test "no printed page number is left in a chapter", %{manifest: m} do
      for ch <- Chapters.all(), ch.num > 0 do
        [first, last] = m["chapters"][to_string(ch.num)]["page_range"]

        for f <- [
              Path.join([@root, "chapters", chapter_file(ch)]),
              Path.join(@public, chapter_file(ch))
            ] do
          left =
            f
            |> File.read!()
            |> String.split(~r/\r?\n/)
            |> Enum.map(&String.trim/1)
            |> Enum.filter(&Regex.match?(~r/^\d{1,3}$/, &1))
            |> Enum.frequencies()
            |> Enum.filter(fn {n, count} ->
              p = String.to_integer(n)
              count == 1 and rem(p, 2) == 1 and p in first..last
            end)
            |> Enum.map(&elem(&1, 0))

          assert left == [],
                 "#{Path.relative_to(f, @root)}: page number(s) #{inspect(left)} left in the text"
        end
      end
    end

    test "page ranges are strictly monotone (chapters 6 and 7 no longer share a range)" do
      ranges = for ch <- Chapters.all(), ch.num > 0, do: ch.page_range

      ranges
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.each(fn [{_, prev_last}, {next_first, _}] -> assert prev_last < next_first end)
    end
  end

  describe "Chunker (pure)" do
    test "clean/1 strips watermark, running headers, page numbers, soft hyphens" do
      raw =
        Enum.join(
          [
            "2.1 Introduction",
            "Active be­hav­",
            "ior of ­these f­ avors things.",
            "",
            "Downloaded from http://direct.mit.edu/books/x.pdf by guest on 24 March 2026",
            "",
            "\f16",
            "",
            "Chapter 2",
            "",
            "next page text",
            "",
            "\fOverview",
            "",
            "17",
            "",
            "more text"
          ],
          "\n"
        )

      out = Chunker.clean(raw)
      assert Chunker.artifacts(out) == []
      assert out =~ "behavior of these favors things."
      refute out =~ "Chapter 2"
      refute out =~ ~r/^17$/m
      assert out =~ "next page text\n\nmore text"
    end

    test "clean/1 drops the recto page number after a list bullet or figure labels (#34)" do
      bullet =
        Enum.join(
          [
            "text",
            "\f10",
            "end of page",
            "Downloaded from http://x",
            "\fOverview",
            "",
            "•",
            "",
            "11",
            "",
            "item"
          ],
          "\n"
        )

      out = Chunker.clean(bullet)
      refute out =~ ~r/^11$/m
      assert out =~ ~r/^•$/m

      # Figure labels around the number are text: only the page number goes.
      labels =
        Enum.join(
          [
            "text",
            "\f180",
            "page",
            "Downloaded from http://x",
            "\fModel-Based Data Analysis",
            "",
            "1",
            "",
            "181",
            "",
            "2"
          ],
          "\n"
        )

      out = Chunker.clean(labels)
      refute out =~ ~r/^181$/m
      assert out =~ ~r/^1$/m
      assert out =~ ~r/^2$/m
    end

    # #34 leftover. Front-matter layout: the title opens the excerpt; a verso page is
    # `\f<roman>` then the bare title; a recto page is `\f<title>` then `<roman>`.
    test "clean/1 strips the Preface running header and roman page numbers, keeps the title" do
      raw =
        Enum.join(
          [
            "\fPreface",
            "An Author",
            "",
            "first page text",
            "",
            "Downloaded from http://x",
            "",
            "\fviii",
            "",
            "Preface",
            "",
            "second page text",
            "",
            "Downloaded from http://x",
            "",
            "\fPreface",
            "",
            "ix",
            "",
            "third page text"
          ],
          "\n"
        )

      out = Chunker.clean(raw)

      assert out ==
               "Preface\nAn Author\n\nfirst page text\n\nsecond page text\n\nthird page text"

      assert Chunker.artifacts(out) == []
      assert :ok = Chunker.verify!(out, "Preface", "chapter 0")
    end

    test "clean/1 leaves roman-shaped symbols alone in a numbered chapter" do
      raw =
        Enum.join(
          [
            "2.1 Introduction",
            "text",
            "",
            "Downloaded from http://x",
            "",
            "\f16",
            "",
            "Chapter 2",
            "",
            "x",
            "",
            "Downloaded from http://x",
            "",
            "\fThe Low Road to Active Inference",
            "",
            "17",
            "",
            "v",
            "",
            "end"
          ],
          "\n"
        )

      out = Chunker.clean(raw)
      assert out == "2.1 Introduction\ntext\n\nx\n\nv\n\nend"

      # A recto page whose number is unknown (no even marker seen yet in the slice):
      # only an arabic number is taken for the page number, never a roman-shaped line.
      unknown = "2.3 Heading\ntext\nDownloaded from http://x\n\fOverview\n\nx\n\nmore"
      assert Chunker.clean(unknown) == "2.3 Heading\ntext\n\nx\n\nmore"
    end

    test "artifacts/1 and verify!/3 report a running header left below the heading" do
      left = "Preface\nAn Author\n\ntext\n\nPreface\n\nmore"
      assert Chunker.artifacts(left) == ["running header"]

      assert Chunker.artifacts("2.1 Introduction\ntext\n\nChapter 2\n\nmore") == [
               "running header"
             ]

      assert Chunker.artifacts("Preface\nAn Author\n\ntext") == []

      assert_raise RuntimeError, ~r/still contains artifacts: running header/, fn ->
        Chunker.verify!(left, "Preface", "chapter 0")
      end
    end

    test "clean/1 maps pi/tau glyph bytes and rejects nothing silently" do
      out = Chunker.clean("G(\u001F) = x and \u001E(i+1) \u0007")
      assert out == "G(π) = x and τ(i+1)"
    end

    test "verify!/3 fails when the first line is not the heading" do
      assert :ok = Chunker.verify!("2.3 Biological Inference\nbody", "2.3", "session")

      assert_raise RuntimeError, ~r/must start with heading "2.3"/, fn ->
        Chunker.verify!("figure axis data\n2.3 Biological", "2.3", "session")
      end
    end

    test "session_bounds/3 locates sessions from headings, not offsets" do
      lines = ["junk", "3.1 Intro", "a", "b", "3.3 Mid", "c", "3.5 End", "d"]

      assert Chunker.session_bounds(lines, {2, 8}, ["3.1", "3.3", "3.5"]) == [
               {2, 4},
               {5, 6},
               {7, 8}
             ]

      assert_raise RuntimeError, ~r/not found/, fn ->
        Chunker.session_bounds(lines, {2, 8}, ["3.1", "3.9"])
      end
    end
  end

  defp first_line(path), do: path |> File.read!() |> String.split(~r/\r?\n/, parts: 2) |> hd()
end
