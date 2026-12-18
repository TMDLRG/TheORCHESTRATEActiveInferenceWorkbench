defmodule WorldModels.Spec.TwoLevelRelease do
  @moduledoc """
  The one place that decides whether the L5 example runs two levels.

  The two-level agent (`docs/decisions/l5-two-level-model.md`) ships to learners only if
  its experiment passes (gates W1, W2 and W3 of that document). Everything a learner sees
  about L5 reads this module, so one edit switches all of it:

    * whether `WorkbenchWeb.SpecCompiler` honours the wire from the upper block
      (`meta_agent`) to the lower block (`sub_agent`), or compiles the spec to one flat
      agent as before;
    * the block descriptions, names and port labels
      (`WorldModels.Spec.BlockSchema`, `WorldModels.Spec.Topology`), the Builder's palette
      group, the example catalogue, the guide, the Labs and Studio labels and the
      verification note.

  ## The two settings

    * `:two_level` — the wire is honoured: a spec with it compiles to one agent with a
      two-level model, and the texts say so.
    * `:design_only` — the wire is drawn, not executed: the spec compiles to one flat agent
      (the model and labels of #65, `docs/decisions/audit-65-l5-relabel.md`). The two-level
      code stays in the tree but no spec reaches it.

  To go back to "design; runs one level", set `@mode :design_only` below and recompile.
  The tests that pin L5's texts assert what the current setting requires.

  The wording of both settings is kept here, side by side (`text/1`), and in the modules
  of `workbench_web` that have longer passages (the example catalogue, the guide, the
  verification note), each of which asks `two_level?/0`.

  ## The experiment's figures

  `@figures` holds the measured shares (0.0 to 1.0) the pass sentence quotes: `h`, `f0`,
  `r` (arms H, F0 and R on the 11x11 maze) and `fl`, `fl1` (the flat agent at temperature
  2 and 1). When it is `nil` the catalogue says that the figures are pending instead of
  printing a sentence without numbers.

  The figures below are the one full run of 18 December 2026: W1, W2 and W3 passed. Each
  is written as runs that reached the goal over runs made, as the report gives them
  (`docs/decisions/evidence/l5/experiment_report.txt`; section 8.5 of the packet). A test
  holds these numbers to that report.
  """

  @mode :two_level
  @figures %{h: 200 / 200, f0: 1 / 60, r: 2 / 60, fl: 100 / 100, fl1: 100 / 100}

  @typedoc "What the upper block's wire does."
  @type mode :: :two_level | :design_only

  @doc "The current setting."
  @spec mode() :: mode()
  def mode, do: unknown(@mode)

  @doc "True when a wired upper block makes the spec a two-level agent."
  @spec two_level?() :: boolean()
  def two_level?, do: mode() == :two_level

  @doc "The experiment's measured shares, or nil before it has run."
  @spec figures() :: %{h: float(), f0: float(), r: float(), fl: float(), fl1: float()} | nil
  def figures, do: unknown(@figures)

  # What a learner reads about the two blocks, per setting. `nil` means "no label: the
  # port or block is shown by its name". Section 6 of the packet ("What learners see")
  # words the two-level texts; the design-only texts are those of #65.
  @texts %{
    two_level: %{
      upper_name: "upper level",
      lower_name: "lower level",
      upper_block:
        "The upper level of one agent's two-level model: regions of the maze. It is not a " <>
          "separate agent: it receives no observation and sends no action to the maze. Its " <>
          "belief over regions is the lower level's belief over tiles, summed by region. It " <>
          "scores plans over regions and passes down its prediction of the next region.",
      upper_block_schema:
        "The upper level of one agent's two-level model: regions of the maze. It is not a " <>
          "separate agent: it receives no observation and sends no action to the maze. Its " <>
          "belief over regions is the lower level's belief over tiles, summed by region. It " <>
          "scores plans over regions and passes down its prediction of the next region.",
      lower_block:
        "The lower level of the same agent: tiles, walls and moves. This is the level that " <>
          "observes the maze and acts. Wired to the upper block, it takes the upper level's " <>
          "prediction of the next region as a preference, added to its preference for the " <>
          "goal. Unwired, it runs alone as one flat agent.",
      lower_block_schema:
        "The lower level of the same agent: tiles, walls and moves. This is the level that " <>
          "observes the maze and acts. Wired to the upper block, it takes the upper level's " <>
          "prediction of the next region as a preference, added to its preference for the " <>
          "goal. Unwired, it runs alone as one flat agent.",
      upper_out_port: "prediction of the next region (the lower level's preference)",
      lower_in_port: "preference for the next region (the upper level's prediction)",
      upper_in_port: "obs (not used: the upper level receives no observation)",
      palette_group: "Two-level model",
      run_label: "Example — L5 Hierarchical (one agent, two levels)"
    },
    design_only: %{
      upper_name: nil,
      lower_name: nil,
      upper_block:
        "Design-only: the upper level of a two-level hierarchy. Labs and Studio do not run it; " <>
          "the spec compiles to one flat agent.",
      upper_block_schema:
        "Design-only: the upper level of a two-level hierarchy. Labs and Studio do not run it; " <>
          "the spec compiles to one flat agent. Its preference output is drawn, not executed.",
      lower_block:
        "Design-only: the lower level. Labs and Studio run it as the one flat agent; it " <>
          "receives nothing from the meta block.",
      lower_block_schema:
        "Design-only: the lower level. Labs and Studio run it as the one flat agent; it " <>
          "receives nothing from the meta block.",
      upper_out_port: "preference (drawn, not executed)",
      lower_in_port: "preference (drawn, not executed)",
      upper_in_port: nil,
      palette_group: "Composition",
      run_label: "Example — L5 Hierarchical (design; runs one level)"
    }
  }

  @typedoc "A text a learner sees about the upper (`meta_agent`) and lower (`sub_agent`) blocks."
  @type text ::
          :upper_name
          | :lower_name
          | :upper_block
          | :upper_block_schema
          | :lower_block
          | :lower_block_schema
          | :upper_out_port
          | :lower_in_port
          | :upper_in_port
          | :palette_group
          | :run_label

  @doc """
  The text of `key` under the current setting, or nil where that setting has none (a
  block or port then shows its plain name). `text/2` gives it for a named setting.
  """
  @spec text(text()) :: String.t() | nil
  def text(key), do: text(mode(), key)

  @doc "The text of `key` under `mode`."
  @spec text(mode(), text()) :: String.t() | nil
  def text(mode, key), do: @texts |> Map.fetch!(mode) |> Map.fetch!(key)

  # The constants pass through the external term format so that the compiler's type
  # checker treats them as unknown. Otherwise it would see that `mode/0` can only
  # return the current setting and flag, in every caller, the code for the other
  # setting as unreachable: callers must handle both settings, whichever is current.
  defp unknown(value), do: value |> :erlang.term_to_binary() |> :erlang.binary_to_term()
end
