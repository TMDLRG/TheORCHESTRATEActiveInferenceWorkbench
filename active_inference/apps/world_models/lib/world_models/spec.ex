defmodule WorldModels.Spec do
  @moduledoc """
  Plan §10.1 — authoritative record of a Builder-composed agent.

  A `Spec` is the persistent artifact the Builder produces and the Runtime
  consumes to instantiate a live `Jido.AgentServer`. Every live agent
  carries its `spec_id` in `%Jido.AgentServer.State{}` so Glass Engine can
  follow a signal back to the composition that produced it.

  The `:hash` field (plan §7.3) is a deterministic 256-bit BLAKE2b-derived digest of the
  canonical form — two specs with the same content hash identically, so
  re-runs + diffs become trivial.
  """

  @enforce_keys [:id, :archetype_id, :family_id, :primary_equation_ids]

  defstruct [
    :id,
    :archetype_id,
    :family_id,
    :primary_equation_ids,
    :bundle_params,
    :blanket,
    :hash,
    :created_at,
    :created_by,
    :topology,
    version: "1.0"
  ]

  @type t :: %__MODULE__{
          id: String.t(),
          archetype_id: String.t(),
          family_id: String.t(),
          primary_equation_ids: [String.t()],
          bundle_params: map(),
          blanket: map(),
          hash: binary(),
          created_at: DateTime.t() | nil,
          created_by: String.t() | nil,
          version: String.t(),
          topology: map() | nil
        }

  @doc """
  Construct a `Spec` from a bare map.

  `:hash` is auto-computed via `provenance_hash/1` if not supplied, making
  it safe for callers to hand in a content map and receive a properly
  content-addressed struct back.
  """
  @spec new(map()) :: t()
  def new(attrs) when is_map(attrs) do
    attrs =
      attrs
      |> Map.put_new(:bundle_params, %{})
      |> Map.put_new(:blanket, %{})
      |> Map.put_new(:created_at, DateTime.utc_now())
      |> Map.put_new(:topology, nil)

    base = struct!(__MODULE__, Map.drop(attrs, [:hash]))

    # Issue #29 item 3: the hash is content-derived; a supplied `:hash` is ignored.
    %{base | hash: provenance_hash(base)}
  end

  @doc """
  Deterministic canonical form — the piece that actually drives behaviour.
  Excludes `:id`, `:created_at`, `:created_by`, `:hash` and the canvas layout
  (`:position` of each node) so that logically identical specs
  (re-registrations, clones, a dragged node) collapse to the same hash.
  """
  @spec canonical_form(t()) :: map()
  def canonical_form(%__MODULE__{} = s) do
    %{
      archetype_id: s.archetype_id,
      family_id: s.family_id,
      primary_equation_ids: Enum.sort(s.primary_equation_ids),
      bundle_params: canonicalize(s.bundle_params),
      blanket: canonicalize(s.blanket),
      topology: canonicalize_topology(s.topology),
      version: s.version
    }
  end

  # Plan §7.3 — topology lists must canonicalize to an order-invariant
  # form so that reordering nodes/edges on the canvas doesn't change the
  # spec's provenance hash. Without this, a user dragging a node changes
  # the hash trivially; with this, only the set of nodes+edges+params
  # matters.
  defp canonicalize_topology(nil), do: nil

  # Issue #33: the topology is normalised first, so a string-keyed (JSON)
  # topology hashes like its atom-keyed twin instead of like an empty one, and
  # `:position` -- pure layout -- is left out.
  defp canonicalize_topology(%{} = t) do
    t = WorldModels.Spec.Topology.normalize(t)

    %{
      nodes: t.nodes |> Enum.map(&canonical_node/1) |> Enum.sort(),
      edges: t.edges |> Enum.map(&canonicalize/1) |> Enum.sort(),
      required_types: Enum.sort(t.required_types)
    }
  end

  defp canonical_node(%{} = n) do
    n
    |> Map.delete(:position)
    |> Map.put(:params, Map.get(n, :params) || %{})
    |> Map.reject(fn {k, v} -> k == :equation_ids and v in [nil, []] end)
    |> canonicalize()
  end

  defp canonical_node(other), do: other

  @doc "256-bit (64 hex chars) digest of the canonical form: BLAKE2b-512 truncated to its first 32 bytes."
  @spec provenance_hash(t()) :: binary()
  def provenance_hash(%__MODULE__{} = s) do
    payload = s |> canonical_form() |> :erlang.term_to_binary([:deterministic])
    :crypto.hash(:blake2b, payload) |> binary_part(0, 32) |> Base.encode16(case: :lower)
  end

  # Maps sort by key order in ETS; recurse to canonicalize nested structures.
  defp canonicalize(nil), do: nil

  defp canonicalize(%_{} = struct) do
    struct
    |> Map.from_struct()
    |> canonicalize()
  end

  # Keys are compared by name: `%{horizon: 3}` and `%{"horizon" => 3}` are the
  # same configuration. Key order is fixed by `:deterministic` term encoding.
  defp canonicalize(m) when is_map(m) do
    Map.new(m, fn {k, v} -> {if(is_atom(k), do: Atom.to_string(k), else: k), canonicalize(v)} end)
  end

  defp canonicalize(l) when is_list(l), do: Enum.map(l, &canonicalize/1)
  defp canonicalize(other), do: other
end
