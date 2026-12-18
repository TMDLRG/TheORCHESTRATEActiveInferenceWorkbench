defmodule WorldModels.Spec.Topology do
  @moduledoc """
  Plan §5 + §12 Phase 7 — the canvas topology a Builder canvas edits.

  A topology is a small map of `%{nodes: [...], edges: [...]}` where:

  - a node is `%{id, type, params \\ %{}, position \\ %{x, y}}`
  - an edge is `%{from_node, from_port, to_node, to_port}`

  Every node type declares its input/output ports with typed sockets so
  the validator can reject nonsense edges client-side (via litegraph's
  built-in slot-type system) and server-side (this module).

  `validate/1` runs the authoritative server-side check. It returns
  `:ok` or `{:error, [reason, ...]}` where reason is a tagged tuple the
  LiveView can render inline on the offending node.
  """

  @type node_spec :: %{
          required(:id) => String.t(),
          required(:type) => String.t(),
          optional(:params) => map(),
          optional(:position) => %{x: number(), y: number()},
          optional(:equation_ids) => [String.t()]
        }

  @type edge_spec :: %{
          required(:from_node) => String.t(),
          required(:from_port) => String.t(),
          required(:to_node) => String.t(),
          required(:to_port) => String.t()
        }

  alias WorldModels.Spec.TwoLevelRelease

  @type t :: %{
          required(:nodes) => [node_spec()],
          required(:edges) => [edge_spec()],
          optional(:required_types) => [String.t()]
        }

  @type error ::
          {:dangling_edge, edge_spec()}
          | {:unknown_node_type, String.t()}
          | {:unknown_port, {String.t(), String.t(), :in | :out}}
          | {:port_type_mismatch, %{edge: edge_spec(), from: atom(), to: atom()}}
          | {:missing_required_type, String.t()}
          | {:malformed_topology, term()}
          | {:malformed_node, term()}
          | {:malformed_edge, term()}
          | {:duplicate_node_id, String.t()}
          | {:duplicate_edge, edge_spec()}
          | {:self_loop, edge_spec()}
          | {:missing_required_input,
             {node_id :: String.t(), type :: String.t(), port :: String.t()}}

  # Port schema per node type. `:ports` is `%{in: %{name => type}, out: %{name => type}}`.
  @node_types %{
    "bundle" => %{
      description: "Generative-model bundle (A/B/C/D/E priors)",
      ports: %{
        in: %{},
        out: %{"bundle" => :bundle}
      }
    },
    "archetype" => %{
      description: "Archetype seed — expands into the full topology",
      ports: %{
        in: %{},
        out: %{"topology" => :topology}
      }
    },
    "equation" => %{
      description: "Reference to a registry equation",
      ports: %{
        in: %{},
        out: %{"equation_id" => :equation_id}
      }
    },
    "perceive" => %{
      description: "eq_4_13_state_belief_update — update beliefs from obs",
      ports: %{
        in: %{"bundle" => :bundle, "obs" => :obs},
        out: %{"beliefs" => :belief}
      }
    },
    "plan" => %{
      description: "eq_4_14_policy_posterior — compute π",
      ports: %{
        in: %{"bundle" => :bundle, "beliefs" => :belief},
        out: %{"policy_posterior" => :policy_posterior, "action" => :action}
      }
    },
    "act" => %{
      description: "Emit action packet to the world plane",
      ports: %{
        in: %{"action" => :action},
        out: %{"signal" => :signal}
      }
    },

    # -- Phase C — matrix-level generative-model blocks ---------------------

    "likelihood_matrix" => %{
      description: "A ∈ ℝ^(|obs| × |states|) — maps hidden states to observations",
      ports: %{in: %{}, out: %{"A" => :matrix_a}}
    },
    "transition_matrix" => %{
      description: "B ∈ ℝ^(|actions| × |states| × |states|) — per-action state dynamics",
      ports: %{in: %{}, out: %{"B" => :matrix_b}}
    },
    "preference_vector" => %{
      description: "C ∈ ℝ^|obs| — log-odds preferences over observations",
      ports: %{in: %{}, out: %{"C" => :vector_c}}
    },
    "prior_vector" => %{
      description: "D ∈ ℝ^|states| — prior over hidden states at t=0",
      ports: %{in: %{}, out: %{"D" => :vector_d}}
    },
    "bundle_assembler" => %{
      description: "Combines A, B, C, D into a unified bundle",
      ports: %{
        in: %{"A" => :matrix_a, "B" => :matrix_b, "C" => :vector_c, "D" => :vector_d},
        out: %{"bundle" => :bundle}
      }
    },

    # -- Phase G — sophisticated planner ------------------------------------

    "sophisticated_planner" => %{
      description: "Deep-horizon belief-propagated policy search (Ch 7)",
      ports: %{
        in: %{"bundle" => :bundle, "beliefs" => :belief},
        out: %{"policy_posterior" => :policy_posterior, "action" => :action}
      }
    },

    # -- Phase H — Dirichlet learners ---------------------------------------

    "dirichlet_a_learner" => %{
      description: "Online Dirichlet update to the A matrix (eq 7.10)",
      ports: %{
        in: %{"bundle" => :bundle, "obs" => :obs, "beliefs" => :belief},
        out: %{"bundle" => :bundle}
      }
    },
    "dirichlet_b_learner" => %{
      description: "Online Dirichlet update to the B tensor per action (eq 7.10)",
      ports: %{
        in: %{"bundle" => :bundle, "beliefs" => :belief, "action" => :action},
        out: %{"bundle" => :bundle}
      }
    },

    # -- Phase F — Skills & Workflows ---------------------------------------

    "skill" => %{
      description: "Drop-in Jido.Skill (entropy, KL, softmax, …)",
      ports: %{in: %{"in" => :any}, out: %{"out" => :any}}
    },
    "workflow" => %{
      description: "Ordered chain of skills — compiled to a Jido.Workflow at deploy",
      ports: %{in: %{"in" => :any}, out: %{"out" => :any}}
    },
    "epistemic_preference" => %{
      description: "Planner configurator — zeroes pragmatic term in G",
      ports: %{in: %{"bundle" => :bundle}, out: %{"bundle" => :bundle}}
    },

    # -- Phase E — composition / hierarchical agents ------------------------

    # The two blocks of the two-level example (L5). Their type ids stay, for saved specs.
    # What they are said to be, their display names and their port labels depend on
    # whether the two-level agent has shipped (`WorldModels.Spec.TwoLevelRelease`): the
    # wire from the upper block's `preference` to the lower block's is then executed
    # (the spec compiles to one agent with a two-level model); before that it is drawn,
    # not executed, and the spec compiles to one flat agent (issue #65).
    "meta_agent" => %{
      description: TwoLevelRelease.text(:upper_block),
      label: TwoLevelRelease.text(:upper_name),
      ports: %{in: %{"obs" => :obs}, out: %{"preference" => :vector_c}},
      port_labels:
        Map.reject(
          %{
            in: %{"obs" => TwoLevelRelease.text(:upper_in_port)},
            out: %{"preference" => TwoLevelRelease.text(:upper_out_port)}
          },
          fn {_dir, labels} -> labels |> Map.values() |> Enum.all?(&is_nil/1) end
        )
    },
    "sub_agent" => %{
      description: TwoLevelRelease.text(:lower_block),
      label: TwoLevelRelease.text(:lower_name),
      ports: %{
        in: %{"bundle" => :bundle, "preference" => :vector_c, "obs" => :obs},
        out: %{"action" => :action}
      },
      port_labels: %{in: %{"preference" => TwoLevelRelease.text(:lower_in_port)}}
    }
  }

  @spec node_types() :: %{String.t() => map()}
  def node_types, do: @node_types

  @doc """
  The label of a port: its name, or what the node type says about it (`:port_labels`).
  The ports of the two-level example's blocks are labelled by what passes through them,
  or as drawn, not executed, while the two-level agent has not shipped
  (`WorldModels.Spec.TwoLevelRelease`, issue #65).
  """
  @spec port_label(String.t(), :in | :out, String.t()) :: String.t()
  def port_label(type, dir, port) do
    get_in(@node_types, [type, :port_labels, dir, port]) || port
  end

  @doc """
  The name a block type is shown by beside its id, or nil when it has none: the
  two-level example's `meta_agent` and `sub_agent` are shown as "upper level" and
  "lower level" once the two-level agent has shipped. The type id itself never changes
  (saved specs hold it).
  """
  @spec type_label(String.t()) :: String.t() | nil
  def type_label(type), do: get_in(@node_types, [type, :label])

  # Inputs a node cannot work without. Ports fed by the world (`obs`) or with a
  # compiler default (`C` on the assembler, `preference` on a sub-agent) are
  # deliberately absent.
  @required_inputs %{
    "perceive" => ["bundle"],
    "plan" => ["bundle", "beliefs"],
    "sophisticated_planner" => ["bundle", "beliefs"],
    "act" => ["action"],
    "bundle_assembler" => ["A", "B", "D"],
    "dirichlet_a_learner" => ["bundle", "beliefs"],
    "dirichlet_b_learner" => ["bundle", "beliefs", "action"],
    "epistemic_preference" => ["bundle"],
    "sub_agent" => ["bundle"]
  }

  @node_fields [:id, :type, :params, :position, :equation_ids]
  @edge_fields [:from_node, :from_port, :to_node, :to_port]

  @doc """
  Give a topology its canonical atom-keyed shape. Accepts atom- or string-keyed
  maps (JSON from the canvas). Entries that are not maps are kept as they are,
  for `validate/1` to report.
  """
  @spec normalize(term()) :: %{nodes: list(), edges: list(), required_types: list()}
  def normalize(%{} = t) do
    %{
      nodes: t |> field(:nodes) |> listify() |> Enum.map(&take_fields(&1, @node_fields)),
      edges: t |> field(:edges) |> listify() |> Enum.map(&take_fields(&1, @edge_fields)),
      required_types: t |> field(:required_types) |> listify()
    }
  end

  def normalize(_), do: %{nodes: [], edges: [], required_types: []}

  defp listify(l) when is_list(l), do: l
  defp listify(_), do: []

  defp take_fields(%{} = m, fields) do
    for k <- fields, {:ok, v} <- [fetch_field(m, k)], into: %{}, do: {k, v}
  end

  defp take_fields(other, _fields), do: other

  defp field(m, k) do
    case fetch_field(m, k) do
      {:ok, v} -> v
      :error -> nil
    end
  end

  defp fetch_field(m, k) do
    with :error <- Map.fetch(m, k), do: Map.fetch(m, Atom.to_string(k))
  end

  @doc """
  The nodes that take part in the model: those connected (through any chain of
  wires) to `perceive`, `act` or a `sub_agent`. Any other block lying unwired on
  the canvas -- a spare planner, for instance -- is not part of it.
  """
  @spec wired_nodes(term()) :: [node_spec()]
  def wired_nodes(topology) do
    %{nodes: nodes, edges: edges} = normalize(topology)
    nodes = Enum.filter(nodes, &well_formed_node?/1)
    edges = Enum.filter(edges, &well_formed_edge?/1)

    roots =
      for %{type: t, id: id} <- nodes,
          t in ["perceive", "act", "sub_agent"],
          do: id

    wired = grow(MapSet.new(roots), edges)
    Enum.filter(nodes, &MapSet.member?(wired, &1.id))
  end

  defp grow(seen, edges) do
    next =
      Enum.reduce(edges, seen, fn e, acc ->
        if MapSet.member?(acc, e.from_node) or MapSet.member?(acc, e.to_node),
          do: acc |> MapSet.put(e.from_node) |> MapSet.put(e.to_node),
          else: acc
      end)

    if MapSet.size(next) == MapSet.size(seen), do: seen, else: grow(next, edges)
  end

  @doc """
  Authoritative server-side check. Never raises: malformed input (missing ids,
  non-map nodes, ...) is reported as a tagged error like any other problem.
  """
  @spec validate(term()) :: :ok | {:error, [error()]}
  def validate(%{} = topology) do
    %{nodes: raw_nodes, edges: raw_edges, required_types: required} = normalize(topology)

    {nodes, bad_nodes} = Enum.split_with(raw_nodes, &well_formed_node?/1)
    {edges, bad_edges} = Enum.split_with(raw_edges, &well_formed_edge?/1)

    errors =
      []
      |> check_container(topology)
      |> prepend_all(Enum.map(bad_nodes, &{:malformed_node, &1}))
      |> prepend_all(Enum.map(bad_edges, &{:malformed_edge, &1}))
      |> prepend_all(Enum.map(duplicates(nodes, & &1.id), &{:duplicate_node_id, &1.id}))
      |> prepend_all(Enum.map(duplicates(edges, & &1), &{:duplicate_edge, &1}))
      |> check_node_types(nodes)
      |> check_required_types(nodes, required)
      |> check_edges(nodes, edges)
      |> check_required_inputs(nodes, edges)

    case errors do
      [] -> :ok
      errs -> {:error, Enum.reverse(errs)}
    end
  end

  def validate(other), do: {:error, [{:malformed_topology, other}]}

  # -- Individual checks ----------------------------------------------------

  defp well_formed_node?(%{id: id, type: type} = n) when is_binary(id) and is_binary(type),
    do: id != "" and (is_nil(Map.get(n, :params)) or is_map(n.params))

  defp well_formed_node?(_), do: false

  defp well_formed_edge?(%{from_node: a, from_port: b, to_node: c, to_port: d}),
    do: is_binary(a) and is_binary(b) and is_binary(c) and is_binary(d)

  defp well_formed_edge?(_), do: false

  defp check_container(errs, topology) do
    bad? =
      Enum.any?([:nodes, :edges, :required_types], fn k ->
        case field(topology, k) do
          nil -> false
          v -> not is_list(v)
        end
      end)

    if bad?, do: [{:malformed_topology, topology} | errs], else: errs
  end

  defp prepend_all(errs, new), do: Enum.reverse(new) ++ errs

  defp duplicates(items, key) do
    items
    |> Enum.group_by(key)
    |> Enum.flat_map(fn
      {_k, [first, _ | _]} -> [first]
      _ -> []
    end)
  end

  defp check_required_inputs(errs, nodes, edges) do
    wired = MapSet.new(edges, &{&1.to_node, &1.to_port})

    missing =
      for n <- nodes,
          port <- Map.get(@required_inputs, n.type, []),
          not MapSet.member?(wired, {n.id, port}),
          do: {:missing_required_input, {n.id, n.type, port}}

    prepend_all(errs, missing)
  end

  defp check_node_types(errs, nodes) do
    Enum.reduce(nodes, errs, fn n, acc ->
      if Map.has_key?(@node_types, n.type),
        do: acc,
        else: [{:unknown_node_type, n.type} | acc]
    end)
  end

  # `bundle` and `bundle_assembler` are interchangeable generative-model
  # sources — a topology that satisfies one satisfies the other. Similarly
  # `sub_agent` is a composite that encapsulates perceive/plan/act, so a
  # hierarchical composition whose sub_agent is wired satisfies the
  # action-loop requirements.
  @equivalences %{
    "bundle" => ["bundle_assembler"],
    "bundle_assembler" => ["bundle"],
    "sophisticated_planner" => ["plan"],
    "perceive" => ["sub_agent"],
    "plan" => ["sophisticated_planner", "sub_agent"],
    "act" => ["sub_agent"]
  }

  defp check_required_types(errs, nodes, required) do
    present = MapSet.new(nodes, & &1.type)

    Enum.reduce(required, errs, fn t, acc ->
      if satisfied?(t, present),
        do: acc,
        else: [{:missing_required_type, t} | acc]
    end)
  end

  defp satisfied?(type, present) do
    MapSet.member?(present, type) or
      Enum.any?(Map.get(@equivalences, type, []), &MapSet.member?(present, &1))
  end

  defp check_edges(errs, nodes, edges) do
    by_id = Map.new(nodes, &{&1.id, &1})

    Enum.reduce(edges, errs, fn e, acc ->
      from = Map.get(by_id, e.from_node)
      to = Map.get(by_id, e.to_node)

      cond do
        is_nil(from) or is_nil(to) ->
          [{:dangling_edge, e} | acc]

        e.from_node == e.to_node ->
          [{:self_loop, e} | acc]

        true ->
          check_port_types(acc, e, from, to)
      end
    end)
  end

  defp check_port_types(errs, edge, from, to) do
    from_spec = @node_types[from.type]
    to_spec = @node_types[to.type]

    from_type = from_spec && get_in(from_spec, [:ports, :out, edge.from_port])
    to_type = to_spec && get_in(to_spec, [:ports, :in, edge.to_port])

    cond do
      is_nil(from_spec) or is_nil(to_spec) ->
        errs

      is_nil(from_type) ->
        [{:unknown_port, {from.type, edge.from_port, :out}} | errs]

      is_nil(to_type) ->
        [{:unknown_port, {to.type, edge.to_port, :in}} | errs]

      from_type != to_type ->
        [{:port_type_mismatch, %{edge: edge, from: from_type, to: to_type}} | errs]

      true ->
        errs
    end
  end
end
