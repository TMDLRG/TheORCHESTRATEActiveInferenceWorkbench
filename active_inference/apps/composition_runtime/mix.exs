defmodule CompositionRuntime.MixProject do
  use Mix.Project

  def project do
    [
      app: :composition_runtime,
      version: "0.1.0",
      build_path: "../../_build",
      config_path: "../../config/config.exs",
      deps_path: "../../deps",
      lockfile: "../../mix.lock",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {CompositionRuntime.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:agent_plane, in_umbrella: true},
      {:shared_contracts, in_umbrella: true},
      {:world_models, in_umbrella: true},
      # Routing uses Jido.Signal directly; no raw send/2 between agents.
      {:jido, path: "../../../jido"},
      # jido_action pins req ~> 0.5 (HIGH advisory, #104); the umbrella root forces 0.7.
      # Repeated here so `mix` run from inside this app resolves too (#74).
      {:req, "~> 0.7.5", override: true}
    ]
  end
end
