defmodule WorkbenchWeb.Regressions.Issue36CurriculumIntegrityTest do
  @moduledoc """
  #36: curriculum metadata drifted from the registries it points at.
  This is the data-integrity test over every chapter/session reference.
  """
  use WorkbenchWeb.ConnCase, async: true

  @moduletag issue: [36]

  alias ActiveInferenceCore.Equations
  alias WorkbenchWeb.Book.{Chapters, Glossary, Sessions}

  @eq_numbers MapSet.new(Equations.all(), & &1.equation_number)

  test "every chapter equation reference resolves in Equations.all()" do
    for ch <- Chapters.all(), n <- ch.equations do
      assert n in @eq_numbers, "chapter #{ch.num} references missing equation #{n}"
    end

    # derived, so each registry equation of chapters 2,3,4,7,8 is listed
    assert Chapters.get(4).equations != []
    assert "4.14" in Chapters.get(4).equations
  end

  test "session 'Eq. N record' links only name registry equations" do
    for s <- Sessions.all(), %{label: label} <- s.workbench do
      case Regex.run(~r/^Eq\. (\d+\.\d+) record$/, label) do
        [_, n] -> assert n in @eq_numbers, "#{s.chapter}/#{s.slug} links missing Eq. #{n}"
        nil -> :ok
      end
    end
  end

  test "every session concept has a glossary entry (no definition-less chips)" do
    for s <- Sessions.all(), key <- s.concepts do
      assert Glossary.get(key), "#{s.chapter}/#{s.slug}: concept #{key} has no glossary entry"
    end
  end

  test "no glossary entry is orphaned: every key is a concept of some session" do
    # Sessions' concept chips are the only route to a glossary entry (the
    # session page, the Qwen page context and the chat bridge all look keys
    # up from `s.concepts`), so an entry no session lists is unreachable.
    used = MapSet.new(for s <- Sessions.all(), key <- s.concepts, do: key)
    orphans = Glossary.all() |> Map.keys() |> Enum.reject(&(&1 in used)) |> Enum.sort()

    assert orphans == [], "glossary keys no session reaches: #{inspect(orphans)}"
  end

  test "quizzes that exist are well formed" do
    for s <- Sessions.all(), q <- s.quiz do
      assert is_binary(q.q) and length(q.choices) >= 2
      assert q.a in 0..(length(q.choices) - 1)
      assert is_binary(q.why)
    end
  end

  test "every session ships a micro-quiz, as the hub promises" do
    for s <- Sessions.all() do
      assert s.quiz != [], "#{s.chapter}/#{s.slug} has no quiz"
    end

    src = File.read!(Path.expand("../../lib/workbench_web/live/learning_live/hub.ex", __DIR__))
    assert src =~ "micro-quiz"
  end

  test "chapter count is derived: 10 numbered chapters + preface, ranges monotone" do
    assert length(Chapters.all()) == 11

    page_ranges = for ch <- Chapters.all(), ch.num >= 1, do: ch.page_range
    assert page_ranges == Enum.sort(page_ranges)
    assert Enum.uniq(page_ranges) == page_ranges
  end

  test "hub heading counts chapters from Chapters.all()", %{conn: conn} do
    body = conn |> get("/learn") |> html_response(200)
    assert body =~ "10 chapters"
    # chapter 10 is rendered
    assert body =~ "/learn/chapter/10"
  end

  test "Qwen learning-hub navigation lists every chapter incl. chapter 10" do
    ctx = WorkbenchWeb.Qwen.PageContext.build(%{"page_type" => "learning_hub"})
    urls = Enum.map(ctx.nav.related, & &1.url)
    assert "/learn/chapter/10" in urls
    assert length(urls) == length(Chapters.all())
  end
end
