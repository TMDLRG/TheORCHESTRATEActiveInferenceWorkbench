defmodule WorkbenchWeb.Cookbook.Refs do
  @moduledoc """
  Resolves the shorthand cross-references of a recipe (`eq-4-13`,
  `high-road/s3`, `fig_4.2`, `pomdp`) to pages that exist (issues #38, #137).

  `path: nil` means the target is not in the suite; callers show plain text then,
  never a dead link.
  """

  alias ActiveInferenceCore.Equations
  alias WorkbenchWeb.Book.{Chapters, Sessions}
  alias WorkbenchWeb.LearningCatalog

  @type ref :: %{label: String.t(), path: String.t() | nil}

  @labs %{
    "bayes" => "bayes-chips",
    "pomdp" => "pomdp-machine",
    "forge" => "free-energy-forge",
    "atlas" => "atlas",
    "frog" => "jumping-frog",
    "tower" => "laplace-tower",
    "anatomy" => "anatomy-studio"
  }

  @doc "All references of a recipe, grouped by kind."
  @spec for_recipe(map()) :: %{
          equations: [ref()],
          sessions: [ref()],
          figures: [ref()],
          labs: [ref()]
        }
  def for_recipe(recipe) do
    refs = fn key, resolve -> recipe |> Map.get(key) |> List.wrap() |> Enum.map(resolve) end

    %{
      equations: refs.("equation_refs", &equation/1),
      sessions: refs.("session_refs", &session/1),
      figures: refs.("figure_refs", &figure/1),
      labs: refs.("labs", &lab/1)
    }
  end

  @doc "The registry record for `eq-4-13`, `eq-b-9` or a full registry id; nil if absent."
  @spec equation_record(term()) :: struct() | nil
  def equation_record(ref) when is_binary(ref) do
    key = ref |> String.downcase() |> String.replace("-", "_")

    Enum.find(Equations.all(), fn eq ->
      id = String.downcase(eq.id)
      id == key or String.starts_with?(id, key <> "_")
    end)
  end

  def equation_record(_), do: nil

  @doc "Resolve an equation reference."
  @spec equation(term()) :: ref()
  def equation(ref) do
    case equation_record(ref) do
      nil -> %{label: "Equation #{number(ref)} (book only, not in the registry)", path: nil}
      eq -> %{label: "Equation #{eq.equation_number}", path: "/equations/#{eq.id}"}
    end
  end

  defp number(ref) do
    ref
    |> to_text()
    |> String.replace_prefix("eq-", "")
    |> String.replace("-", ".")
    |> String.upcase()
  end

  @doc "Resolve `chapter-slug/s<ordinal>`."
  @spec session(term()) :: ref()
  def session(ref) do
    with [chapter_slug, "s" <> n] <- ref |> to_text() |> String.split("/"),
         %{} = chapter <- Chapters.find(chapter_slug),
         {ordinal, ""} <- Integer.parse(n),
         %{} = s <- Enum.find(Sessions.for_chapter(chapter.num), &(&1.ordinal == ordinal)) do
      %{
        label: "Chapter #{chapter.num}, session #{ordinal}: #{s.title}",
        path: "/learn/session/#{chapter.num}/#{s.slug}"
      }
    else
      _ -> %{label: "Session #{to_text(ref)}", path: nil}
    end
  end

  @doc "Resolve `fig_4.2` to its extracted image."
  @spec figure(term()) :: ref()
  def figure(ref) do
    number = ref |> to_text() |> String.replace_prefix("fig_", "")
    file = "book/figures/fig_" <> String.replace(number, ".", "_") <> ".png"
    exists? = File.exists?(Application.app_dir(:workbench_web, "priv/static/" <> file))
    %{label: "Figure #{number}", path: if(exists?, do: "/" <> file)}
  end

  @doc "Resolve a lab key (`pomdp`) or catalogue slug (`pomdp-machine`)."
  @spec lab(term()) :: ref()
  def lab(ref) do
    key = to_text(ref)

    case LearningCatalog.find(Map.get(@labs, key, key)) do
      nil -> %{label: "Lab #{key}", path: nil}
      lab -> %{label: lab.title, path: "/learninglabs/" <> lab.file}
    end
  end

  defp to_text(ref) when is_binary(ref), do: ref
  defp to_text(ref), do: inspect(ref)
end
