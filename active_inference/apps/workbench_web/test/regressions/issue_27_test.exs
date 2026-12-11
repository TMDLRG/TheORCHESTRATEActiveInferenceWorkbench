defmodule WorkbenchWeb.Regressions.Issue27Test do
  @moduledoc "#27: the documented placeholder SECRET_KEY_BASE must not boot a prod release."
  use ExUnit.Case, async: false

  @moduletag issue: [27]

  @runtime Path.expand("../../../../config/runtime.exs", __DIR__)
  @env_example Path.expand("../../../../../.env.example", __DIR__)

  defp read_prod_config(secret) do
    dir = Path.join(System.tmp_dir!(), "issue27_mnesia_#{System.unique_integer([:positive])}")
    saved = for k <- ["SECRET_KEY_BASE", "MNESIA_DIR"], into: %{}, do: {k, System.get_env(k)}

    System.put_env("MNESIA_DIR", dir)

    if secret,
      do: System.put_env("SECRET_KEY_BASE", secret),
      else: System.delete_env("SECRET_KEY_BASE")

    try do
      Config.Reader.read!(@runtime, env: :prod, target: :host)
    after
      for {k, v} <- saved, do: if(v, do: System.put_env(k, v), else: System.delete_env(k))
      File.rm_rf(dir)
    end
  end

  test ".env.example no longer ships a usable secret" do
    line =
      @env_example
      |> File.read!()
      |> String.split(~r/\r?\n/)
      |> Enum.find(&String.starts_with?(&1, "SECRET_KEY_BASE="))

    assert line == "SECRET_KEY_BASE="
  end

  test "the old documented placeholder is rejected" do
    placeholder =
      "replace-me-with-a-64-plus-character-secret-generated-from-mix-phx-gen-secret"

    assert_raise RuntimeError, ~r/placeholder or shorter than 64/, fn ->
      read_prod_config(placeholder)
    end
  end

  test "a short secret is rejected" do
    assert_raise RuntimeError, ~r/placeholder or shorter than 64/, fn ->
      read_prod_config("short")
    end
  end

  test "a missing secret is still rejected" do
    assert_raise RuntimeError, ~r/missing/, fn -> read_prod_config(nil) end
  end

  test "a real 64+ byte secret boots" do
    secret = Base.url_encode64(:crypto.strong_rand_bytes(64), padding: false)
    cfg = read_prod_config(secret)
    assert get_in(cfg, [:workbench_web, WorkbenchWeb.Endpoint, :secret_key_base]) == secret
  end
end
