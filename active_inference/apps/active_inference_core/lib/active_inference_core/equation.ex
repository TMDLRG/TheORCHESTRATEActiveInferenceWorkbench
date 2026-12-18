defmodule ActiveInferenceCore.Equation do
  @moduledoc """
  A single extracted equation with strict source traceability.

  The schema follows the extraction ledger specified in the build brief.
  Every field is mandatory. `source_text_equation` is preserved verbatim
  (as best as Unicode text allows) from the book; `normalized_latex` is
  a rewritten form for rendering, but the original is kept so the reader
  can audit fidelity. Anything in `source_text_equation` that is not printed
  in the book's equation itself is labelled there with where it comes from.

  ## Verification status

    * `:verified_against_source` — checked against the book's equation text.
    * `:verified_against_source_and_appendix` — also checked against the
      appendix derivation.
    * `:corrected_apparent_erratum` — checked against the book, which prints
      what appears to be a typographical error. `source_text_equation` keeps the
      printed form (marked as printed), `normalized_latex` holds the corrected
      form derived from the book's own neighbouring equations, and
      `verification_notes` gives that derivation.
    * `:extracted_uncertain` — extracted from the source but not independently
      confirmed.
    * `:unavailable` — no source available.

  `statuses/0` lists them with these meanings, for pages that explain them.
  """

  # Most to least confirmed; the meanings are the moduledoc's, in short.
  @statuses [
    verified_against_source_and_appendix:
      "Checked against the book's equation and against the appendix derivation.",
    verified_against_source: "Checked against the book's equation text.",
    corrected_apparent_erratum:
      "Checked against the book, which prints what appears to be a typographical error; " <>
        "the record keeps the printed form and gives the corrected one, derived from the book's neighbouring equations.",
    extracted_uncertain: "Extracted from the source but not independently confirmed.",
    unavailable: "No source available."
  ]

  @enforce_keys [
    :id,
    :source_title,
    :chapter,
    :section,
    :equation_number,
    :source_text_equation,
    :normalized_latex,
    :symbols,
    :model_family,
    :model_type,
    :conceptual_role,
    :implementation_role,
    :dependencies,
    :verification_status,
    :verification_notes
  ]

  defstruct @enforce_keys

  @type model_type :: :general | :discrete | :continuous | :hybrid
  @type verification ::
          :verified_against_source
          | :verified_against_source_and_appendix
          | :corrected_apparent_erratum
          | :extracted_uncertain
          | :unavailable

  @type t :: %__MODULE__{
          id: String.t(),
          source_title: String.t(),
          chapter: String.t(),
          section: String.t(),
          equation_number: String.t() | nil,
          source_text_equation: String.t(),
          normalized_latex: String.t(),
          symbols: [%{name: String.t(), meaning: String.t()}],
          model_family: String.t(),
          model_type: model_type,
          conceptual_role: String.t(),
          implementation_role: String.t(),
          dependencies: [String.t()],
          verification_status: verification,
          verification_notes: String.t()
        }

  @doc """
  Every verification status, most to least confirmed, with its meaning
  (the moduledoc's "Verification status" list).
  """
  @spec statuses() :: [{verification(), String.t()}]
  def statuses, do: @statuses
end
