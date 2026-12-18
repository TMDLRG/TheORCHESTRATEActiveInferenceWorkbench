defmodule AgentPlane.MixProject do
  use Mix.Project

  def project do
    [
      app: :agent_plane,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {AgentPlane.Application, []}
    ]
  end

  defp deps do
    [
      {:active_inference_core, in_umbrella: true},
      {:shared_contracts, in_umbrella: true},
      {:world_models, in_umbrella: true},
      # Native JIDO — from the local worktree in this workspace so the
      # workbench is pinned to the exact JIDO code in `../../jido`.
      {:jido, path: "../../../jido"},
      # AgentPlane.Actions.HierarchicalPlan declares its parameters with a Zoi schema.
      # Jido brings Zoi in already (jido_action requires ~> 0.17); it is named here so
      # this app's own use of it is declared (#117).
      {:zoi, "~> 0.17"},
      # jido_action pins req ~> 0.5 (HIGH advisory, #104); the umbrella root forces 0.7.
      # Repeated here so `mix` run from inside this app resolves too (#74).
      {:req, "~> 0.7.5", override: true},
      # NOTE: lib/ has NO dependency on :world_plane -- the agent plane never
      # imports world-plane types or modules (plane_separation_test enforces it).
      # Its *tests* build worlds (WorldPlane.Worlds / BirdMeadow), so the
      # dependency exists in :test only; without it `cd apps/agent_plane && mix test`
      # fails with UndefinedFunctionError (issue #74).
      {:world_plane, in_umbrella: true, only: :test}
    ]
  end
end
