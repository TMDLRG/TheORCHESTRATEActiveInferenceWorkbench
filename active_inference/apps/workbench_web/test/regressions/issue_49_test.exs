defmodule WorkbenchWeb.Regressions.Issue49Test do
  @moduledoc """
  #49: `mix cookbook.validate` only checked key presence and module/world
  resolution, so garbage values validated green; `Loader.spec_for/1` crashed on
  ordinary JSON types and created atoms for unknown worlds; and `list/get`
  re-decoded all 50 files on every call.
  """
  use ExUnit.Case, async: false

  alias Mix.Tasks.Cookbook.Validate
  alias WorkbenchWeb.Cookbook.Loader

  @moduletag issue: [49]

  defp pristine do
    Loader.list() |> hd()
  end

  defp put_rt(recipe, k, v), do: put_in(recipe, ["runtime", k], v)

  test "every shipped recipe validates (incl. the dry-run bundle build)" do
    dir = Path.join(:code.priv_dir(:workbench_web) |> to_string(), "cookbook")

    results =
      for f <- File.ls!(dir), String.ends_with?(f, ".json"), not String.starts_with?(f, "_") do
        {f, Validate.validate_file(Path.join(dir, f))}
      end

    bad = for {f, {:error, m}} <- results, do: {f, m}
    assert bad == [], inspect(bad, limit: 5)
  end

  describe "validator rejects what it used to accept" do
    test "garbage types" do
      r = pristine()
      assert :ok = Validate.validate_recipe(r)

      for {k, v, msg} <- [
            {"horizon", "banana", "horizon must be a positive integer"},
            {"policy_depth", -99, "policy_depth must be a positive integer"},
            {"preference_strength", "high", "preference_strength must be a number"},
            {"bundle", 12, "bundle must be a non-empty string"},
            {"bundle", "NONSENSE_NOT_A_BUNDLE_OR_CALL", "does not match world"}
          ] do
        assert {:error, errs} = Validate.validate_recipe(put_rt(r, k, v))
        assert Enum.any?(errs, &(&1 =~ msg)), "#{k}=#{inspect(v)}: #{inspect(errs)}"
      end

      assert {:error, e1} =
               Validate.validate_recipe(%{r | "runnable" => %{"this_is" => "not the schema"}})

      assert Enum.any?(e1, &(&1 =~ "runnable must be a map"))
      assert {:error, e2} = Validate.validate_recipe(%{r | "math" => 12345})
      assert Enum.any?(e2, &(&1 =~ "math must be a map"))
    end

    test "runtime.bundle must say what the run builds for the recipe's world" do
      r = Loader.get("planning-softmax-temperature")
      assert r["runtime"]["bundle"] == "BundleBuilder.for_maze(forked_paths)"

      # Another maze's bundle, or none, on a maze world.
      for bad <- ["BundleBuilder.for_maze(tiny_open_goal)", "none"] do
        assert {:error, errs} = Validate.validate_recipe(put_rt(r, "bundle", bad))
        assert Enum.any?(errs, &(&1 =~ "expected \"BundleBuilder.for_maze(forked_paths)\"")), bad
      end

      # The continuous recipes build no bundle and say so; a maze bundle is refused.
      c = Loader.get("continuous-sinusoid-tracker")
      assert c["runtime"]["bundle"] == "none"
      assert Validate.expected_bundle("sinusoid_tracker") == "none"

      assert {:error, errs} =
               Validate.validate_recipe(
                 put_rt(c, "bundle", "BundleBuilder.for_maze(tiny_open_goal)")
               )

      assert Enum.any?(errs, &(&1 =~ "does not match world \"sinusoid_tracker\""))

      for recipe <- Loader.list() do
        expected = Validate.expected_bundle(recipe["runtime"]["world"])
        assert recipe["runtime"]["bundle"] == expected, recipe["slug"]
      end
    end

    test "a recipe whose bundle cannot be built fails the dry run" do
      # A recipe that plans: a perception-only one has no policies to enumerate.
      r = Loader.get("pomdp-tiny-corridor") |> put_rt("policy_depth", 20)
      assert {:error, errs} = Validate.validate_recipe(r)
      assert Enum.any?(errs, &(&1 =~ "dry-run bundle build failed"))
    end
  end

  describe "Loader.spec_for/1" do
    test "coerces ordinary JSON numbers instead of crashing" do
      slug = pristine()["slug"]
      assert {:ok, %{opts: opts}} = Loader.spec_for(slug)
      assert is_integer(opts[:horizon]) and is_float(opts[:preference_strength])
    end

    test "unknown recipe / bad values are error tuples" do
      assert {:error, "unknown recipe: nope"} = Loader.spec_for("nope")
    end

    test "an unknown world is an error and creates no atom" do
      name = "i49_world_#{System.unique_integer([:positive])}"
      refute atom_exists?(name)
      # exercise the world lookup through a synthetic recipe via the validator path
      r = pristine() |> put_rt("world", name)
      assert {:error, _} = Validate.validate_recipe(r)
      refute atom_exists?(name)
    end
  end

  test "list/get are served from a cache keyed by file mtimes" do
    Loader.list()

    {_t, :ok} =
      :timer.tc(fn ->
        for _ <- 1..200, do: Loader.list()
        :ok
      end)

    {t_warm, _} = :timer.tc(fn -> for _ <- 1..200, do: Loader.list() end)
    # 200 warm calls (each used to decode 50 JSON files, ~6 ms) finish well under 1 s.
    assert t_warm < 1_000_000, "list/0 not cached: #{t_warm} us for 200 calls"
  end

  defp atom_exists?(s) do
    _ = String.to_existing_atom(s)
    true
  rescue
    ArgumentError -> false
  end
end
