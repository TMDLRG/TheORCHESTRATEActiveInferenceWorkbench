defmodule WorkbenchWeb.Docs.ApiCatalog do
  @moduledoc """
  Introspection helper for the in-app `/guide/technical/apps` and
  `/guide/technical/api/:module` pages. Enumerates modules by umbrella
  app and extracts `@doc` / `@spec` from compiled BEAM files via
  `Code.fetch_docs/1`.

  Nothing here is clever — it's a thin wrapper over standard Elixir
  introspection, grouped by umbrella app for rendering.
  """

  @umbrella_apps [
    :active_inference_core,
    :shared_contracts,
    :world_plane,
    :agent_plane,
    :world_models,
    :composition_runtime,
    :workbench_web
  ]

  @typedoc "Per-module catalog entry used by the Technical LiveViews."
  @type module_entry :: %{
          module: module(),
          doc: String.t() | nil,
          functions: [function_entry()]
        }

  @typedoc "Per-function doc entry."
  @type function_entry :: %{
          name: atom(),
          arity: non_neg_integer(),
          doc: String.t() | nil,
          spec: String.t() | nil
        }

  @doc "List of umbrella app atoms we document."
  @spec apps() :: [atom()]
  def apps, do: @umbrella_apps

  @doc """
  Return `[module_entry]` for every public module belonging to `app`.

  Uses `Application.spec(app, :modules)` to list modules and filters out
  test-support modules plus anonymous `:"Elixir.Anonymous"` fragments.
  """
  @spec modules_for(atom()) :: [module_entry()]
  def modules_for(app) when app in @umbrella_apps do
    case Application.spec(app, :modules) do
      nil ->
        []

      mods ->
        mods
        |> Enum.reject(&hidden?/1)
        |> Enum.sort()
        |> Enum.map(&describe/1)
    end
  end

  def modules_for(_), do: []

  @doc "Catalog for every umbrella app, grouped by app atom."
  @spec all() :: [{atom(), [module_entry()]}]
  def all do
    # Introspecting ~185 modules (`Code.fetch_docs`) costs ~100 ms, so the catalog is
    # cached (#123). The key covers the module set AND each module's .beam content (its
    # size and CRC32, not its mtime: a recompile invalidates it, #283 #338), and a cold
    # build is single-flight: concurrent callers wait for the first builder instead of
    # each introspecting everything.
    #
    # Reading ~200 beam files per call would defeat the cache, so the stamp is only
    # re-validated every `:api_catalog_recheck_ms` (default 1000) per VM.
    now = System.monotonic_time(:millisecond)
    recheck = Application.get_env(:workbench_web, :api_catalog_recheck_ms, 1_000)

    case :persistent_term.get({__MODULE__, :all}, nil) do
      {_key, catalog, checked} when now - checked < recheck ->
        catalog

      cache ->
        key = cache_key()

        case cache do
          {^key, catalog, _} ->
            :persistent_term.put({__MODULE__, :all}, {key, catalog, now})
            catalog

          _ ->
            build_single_flight(key)
        end
    end
  end

  defp build_single_flight(key) do
    :global.trans({{__MODULE__, :build}, self()}, fn ->
      case :persistent_term.get({__MODULE__, :all}, nil) do
        {^key, catalog, _} ->
          catalog

        _ ->
          catalog = Enum.map(@umbrella_apps, &{&1, modules_for(&1)})

          :persistent_term.put(
            {__MODULE__, :all},
            {key, catalog, System.monotonic_time(:millisecond)}
          )

          bump_builds()
          catalog
      end
    end)
  end

  defp cache_key do
    @umbrella_apps
    |> Enum.flat_map(&(Application.spec(&1, :modules) || []))
    |> Enum.map(fn mod ->
      stamp =
        case :code.which(mod) do
          path when is_list(path) ->
            # The file's CONTENT, not its whole-second mtime and size: a same-size
            # recompile within one second must still invalidate (#338).
            case File.read(path) do
              {:ok, bytes} -> {byte_size(bytes), :erlang.crc32(bytes)}
              _ -> nil
            end

          _ ->
            nil
        end

      {mod, stamp}
    end)
    |> :erlang.phash2()
  end

  defp bump_builds do
    :persistent_term.put({__MODULE__, :builds}, build_count() + 1)
  end

  @doc "How many times the catalog has been (re)built in this VM (test/diagnostic aid)."
  @spec build_count() :: non_neg_integer()
  def build_count, do: :persistent_term.get({__MODULE__, :builds}, 0)

  @doc """
  Fetch a single module_entry by module name. Accepts atoms or strings
  (`"ActiveInferenceCore.DiscreteTime"` or
  `"Elixir.ActiveInferenceCore.DiscreteTime"`). Returns `nil` if the module is
  not a public module of an umbrella app.

  Strings are resolved against the umbrella apps' own module lists (not
  `String.to_existing_atom/1`), so a real module that has not been loaded yet is
  found, and a non-umbrella module (`"Elixir.File"`) or an unknown name is not
  (issue #140).
  """
  @spec fetch(module() | String.t()) :: module_entry() | nil
  def fetch(module) when is_atom(module), do: describe(module)

  def fetch(module) when is_binary(module) do
    name = String.replace_prefix(module, "Elixir.", "")

    @umbrella_apps
    |> Enum.flat_map(&(Application.spec(&1, :modules) || []))
    |> Enum.reject(&hidden?/1)
    |> Enum.find(&(Atom.to_string(&1) == "Elixir." <> name))
    |> case do
      nil -> nil
      mod -> describe(mod)
    end
  end

  # ---- internal ------------------------------------------------------

  defp hidden?(module) do
    name = Atom.to_string(module)

    String.contains?(name, ".Application") ||
      String.contains?(name, ".MixProject") ||
      String.starts_with?(name, "Elixir.Anonymous") ||
      not String.starts_with?(name, "Elixir.")
  end

  defp describe(module) do
    {doc, functions} = fetch_docs(module)
    %{module: module, doc: doc, functions: functions}
  end

  defp fetch_docs(module) do
    case Code.fetch_docs(module) do
      {:docs_v1, _anno, _lang, _format, module_doc, _meta, entries} ->
        {extract_string(module_doc), extract_functions(entries, module)}

      _ ->
        {nil, []}
    end
  end

  defp extract_functions(entries, module) do
    specs = read_specs(module)

    entries
    |> Enum.filter(fn
      {{:function, _, _}, _, _, _, _} -> true
      _ -> false
    end)
    |> Enum.map(fn {{:function, name, arity}, _anno, _sig, doc, _meta} ->
      %{
        name: name,
        arity: arity,
        doc: extract_string(doc),
        spec: Map.get(specs, {name, arity})
      }
    end)
    |> Enum.sort_by(&{&1.name, &1.arity})
  end

  defp read_specs(module) do
    case Code.Typespec.fetch_specs(module) do
      {:ok, specs} ->
        specs
        |> Enum.map(fn {sig, defs} ->
          rendered = defs |> List.first() |> to_spec_string(sig, module)
          {sig, rendered}
        end)
        |> Map.new()

      _ ->
        %{}
    end
  end

  defp to_spec_string(ast, {name, _arity}, module) do
    try do
      Code.Typespec.spec_to_quoted(name, ast) |> Macro.to_string()
    rescue
      _ -> inspect({module, name})
    end
  end

  defp extract_string(%{"en" => s}) when is_binary(s), do: s
  defp extract_string(s) when is_binary(s), do: s
  defp extract_string(_), do: nil
end
