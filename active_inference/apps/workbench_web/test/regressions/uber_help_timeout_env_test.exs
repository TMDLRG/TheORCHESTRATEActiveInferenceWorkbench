defmodule WorkbenchWeb.Regressions.UberHelpTimeoutEnvTest do
  @moduledoc """
  The tutor drawer waits 45 s for the local model by default. A model on a loaded CPU can need
  longer (observed 18 December 2026), so `UBER_HELP_TIMEOUT_MS` sets it, within 5 s to 300 s.
  """
  use ExUnit.Case, async: false

  @runtime Path.expand("../../../../config/runtime.exs", __DIR__)

  defp read_config(value) do
    saved = System.get_env("UBER_HELP_TIMEOUT_MS")

    if value,
      do: System.put_env("UBER_HELP_TIMEOUT_MS", value),
      else: System.delete_env("UBER_HELP_TIMEOUT_MS")

    try do
      Config.Reader.read!(@runtime, env: :test, target: :host)
    after
      if saved,
        do: System.put_env("UBER_HELP_TIMEOUT_MS", saved),
        else: System.delete_env("UBER_HELP_TIMEOUT_MS")
    end
  end

  test "unset: the controller's default (45 s) applies" do
    refute get_in(read_config(nil), [:workbench_web, :uber_help_timeout_ms])
    refute get_in(read_config(""), [:workbench_web, :uber_help_timeout_ms])
  end

  test "a value in range is used" do
    assert get_in(read_config("120000"), [:workbench_web, :uber_help_timeout_ms]) == 120_000
  end

  test "a value out of range or not a number refuses to boot" do
    for bad <- ["1000", "999999999", "soon", "45s", "-5"] do
      assert_raise RuntimeError, ~r/UBER_HELP_TIMEOUT_MS must be a whole number/, fn ->
        read_config(bad)
      end
    end
  end
end
