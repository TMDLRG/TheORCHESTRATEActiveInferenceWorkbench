defmodule Mix.Tasks.WorkbenchWeb.ChunkBook do
  @moduledoc """
  Slice the root `book_9780262369978 (1).txt` into per-chapter text files
  under `priv/book/chapters/ch{NN}.txt` (01..10, plus `preface.txt`) and
  per-session excerpts under `priv/book/sessions/{chapter_slug}__{session_slug}.txt`.

  These files are consumed by:
    * the session page (Read-Mode excerpt),
    * the ClaudeSpeak narrator (full-chapter read-aloud),
    * the LibreChat per-chapter RAG preset (file uploads),
    * the uber-help context injection for Qwen.

  Chapter/session boundaries are located from heading markers (`N.M Title`);
  page furniture is stripped and the task fails if an excerpt does not start at
  its heading or still contains artifacts (see `WorkbenchWeb.Book.Chunker`).
  `priv/book/manifest.json` records the resulting source line and page ranges.

  Idempotent. Source lives one level above the umbrella:

      WorldModels/book_9780262369978 (1).txt
      WorldModels/active_inference/apps/workbench_web/priv/book/chapters/ch04.txt
  """
  @shortdoc "Slice the book TXT into per-chapter + per-session files"

  use Mix.Task

  alias WorkbenchWeb.Book.Chunker

  @impl true
  def run(_args) do
    # Resolve repo root from current working directory. Task is run from
    # either the umbrella (WorldModels/active_inference) or the app dir.
    cwd = File.cwd!()

    repo_root =
      cond do
        File.exists?(Path.join(cwd, "book_9780262369978 (1).txt")) ->
          cwd

        File.exists?(Path.join(cwd, "../book_9780262369978 (1).txt")) ->
          Path.expand("..", cwd)

        File.exists?(Path.join(cwd, "../../book_9780262369978 (1).txt")) ->
          Path.expand("../..", cwd)

        File.exists?(Path.join(cwd, "../../../book_9780262369978 (1).txt")) ->
          Path.expand("../../..", cwd)

        true ->
          nil
      end

    src =
      if repo_root do
        candidates = ["book_9780262369978 (1).txt", "book_9780262369978.txt"]

        Enum.find_value(candidates, fn c ->
          full = Path.join(repo_root, c)
          if File.exists?(full), do: full
        end)
      end

    committed = Path.expand("../../../priv/book/chapters", __DIR__)

    if src == nil and Path.wildcard(Path.join(committed, "ch*.txt")) != [] do
      # The sliced chapters are committed; the raw book TXT is gitignored and
      # absent on a fresh clone, which must not be an error (#47).
      Mix.shell().info(
        "No book TXT source; using the committed chapters in " <>
          "#{Path.relative_to_cwd(committed)} (nothing to chunk)."
      )
    else
      run_chunk(src, cwd, repo_root)
    end
  end

  defp run_chunk(src, cwd, repo_root) do
    unless src do
      Mix.shell().error(
        "book TXT not found (cwd=#{cwd}). See BOOK_SOURCES.md at the repo root " <>
          "for how to supply `book_9780262369978 (1).txt` locally. The book is " <>
          "CC BY-NC-ND from MIT Press; local copies are gitignored."
      )

      exit({:shutdown, 1})
    end

    lines = src |> File.read!() |> Chunker.split_lines()
    Mix.shell().info("Book TXT: #{Path.relative_to_cwd(src)}, #{length(lines)} lines")

    # Chapter excerpts are public (served under /book/chapters for the browser
    # TTS fallback); session excerpts stay server-side (priv/book/sessions).
    public_root = Path.join(repo_root, "active_inference/apps/workbench_web/priv/static/book")
    priv_root = Path.join(repo_root, "active_inference/apps/workbench_web/priv/book")
    dest_ch = Path.join(public_root, "chapters")
    dest_sess = Path.join(priv_root, "sessions")
    # Also mirror chapters under priv/book/chapters so SpeechController still finds them.
    dest_ch_priv = Path.join(priv_root, "chapters")
    File.mkdir_p!(dest_ch)
    File.mkdir_p!(dest_ch_priv)
    File.mkdir_p!(dest_sess)

    # Ranges come from heading markers in the source, never from hand-kept
    # offsets (#34). Raises when a marker is missing.
    chapters = WorkbenchWeb.Book.Chapters.all()
    sessions = WorkbenchWeb.Book.Sessions.all()
    ch_bounds = Map.new(chapters, &{&1.num, Chunker.chapter_bounds(lines, &1.num)})
    pages = Chunker.page_ranges(lines, ch_bounds)

    ch_manifest =
      for ch <- chapters, into: %{} do
        {a, b} = Map.fetch!(ch_bounds, ch.num)
        text = lines |> slice(a, b) |> Chunker.clean()
        heading = if ch.num == 0, do: "Preface", else: "#{ch.num}.1"
        Chunker.verify!(text, heading, "chapter #{ch.num}")

        name =
          case ch.num do
            0 -> "preface.txt"
            n -> "ch#{String.pad_leading(Integer.to_string(n), 2, "0")}.txt"
          end

        File.write!(Path.join(dest_ch, name), text)
        File.write!(Path.join(dest_ch_priv, name), text)

        entry = %{"txt_lines" => [a, b], "start_heading" => heading}

        entry =
          case Map.fetch(pages, ch.num) do
            {:ok, {pa, pb}} -> Map.put(entry, "page_range", [pa, pb])
            :error -> entry
          end

        {to_string(ch.num), entry}
      end

    sess_manifest =
      chapters
      |> Enum.flat_map(fn ch ->
        ch_sessions = Enum.filter(sessions, &(&1.chapter == ch.num))
        headings = Enum.map(ch_sessions, & &1.start_heading)
        bounds = Chunker.session_bounds(lines, Map.fetch!(ch_bounds, ch.num), headings)

        for {sess, {a, b}} <- Enum.zip(ch_sessions, bounds) do
          text = lines |> slice(a, b) |> Chunker.clean()
          Chunker.verify!(text, sess.start_heading, "session #{ch.slug}/#{sess.slug}")
          File.write!(Path.join(dest_sess, "#{ch.slug}__#{sess.slug}.txt"), text)

          {"#{ch.num}/#{sess.slug}",
           %{"txt_lines" => [a, b], "start_heading" => sess.start_heading}}
        end
      end)
      |> Map.new()

    manifest = %{"chapters" => ch_manifest, "sessions" => sess_manifest}

    File.write!(
      Path.join(priv_root, "manifest.json"),
      Jason.encode!(manifest, pretty: true) <> "\n"
    )

    Mix.shell().info(
      "Wrote #{length(chapters)} chapter files, #{length(sessions)} session excerpts " <>
        "and manifest.json."
    )
  end

  defp slice(lines, a, b), do: lines |> Enum.slice((a - 1)..(b - 1)) |> Enum.join("\n")
end
