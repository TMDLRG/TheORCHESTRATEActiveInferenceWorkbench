defmodule AgentPlane.Actions.Act do
  @moduledoc """
  JIDO action: emit a `SharedContracts.ActionPacket` through a JIDO
  `Directive.Emit` signal.

  Preconditions: `:last_action` has been set by a prior `Plan` action and
  the agent's blanket is non-nil.

  Post-conditions:

    * Telemetry for the current step is prepended to `:telemetry` (a bounded ring,
      see issue #108).
    * A `Jido.Signal` of type `"active_inference.action"` is emitted.
  """

  use Jido.Action,
    name: "act",
    description:
      "Emit the chosen action as a blanket-compliant ActionPacket (eq. 2.5 action term).",
    schema: [
      dispatch: [type: :any, default: nil]
    ]

  alias Jido.Agent.Directive
  alias Jido.Signal
  alias SharedContracts.ActionPacket

  @impl true
  def run(%{dispatch: dispatch}, context) do
    state = context.state

    cond do
      is_nil(state.last_action) ->
        {:error, "Act invoked before Plan; state.last_action is nil"}

      # Issue #107: an agent that never perceived (t = -1) has no business
      # emitting a world action — e.g. `cmd(agent, [Perceive, Plan, Act])` with the
      # observation-less Perceive failing must not still Emit.
      state.t < 0 ->
        {:error, "Act invoked before Perceive; no observation has been processed (t = -1)"}

      true ->
        do_act(state, dispatch)
    end
  end

  defp do_act(state, dispatch) do
    packet =
      ActionPacket.new(%{
        # Issue #28 section 9: the tick index the action was chosen at (state.t after
        # Perceive), matching the Episode-applied packet (t = steps), not state.t + 1.
        t: state.t,
        action: state.last_action,
        agent_id: state.agent_id,
        blanket: state.blanket
      })

    telemetry_entry = %{
      t: state.t,
      selected_action: state.last_action,
      policy_posterior: state.policy_posterior,
      f: state.last_f,
      g: state.last_g,
      marginal_state_belief: state.marginal_state_belief,
      best_policy_index: state.last_policy_best_idx,
      emitted_packet: packet
    }

    # Issue #108: bounded ring (most recent first), not an ever-growing list. The
    # full history lives in the event log; size via
    # `config :agent_plane, :agent_telemetry_ring` (default 5).
    ring = Application.get_env(:agent_plane, :agent_telemetry_ring, 5)
    new_state = %{telemetry: Enum.take([telemetry_entry | state.telemetry], max(ring, 1))}

    # Plan §10.4 — every action emission carries the provenance tuple so
    # Glass Engine can trace: signal → agent_id → bundle_id → family_id
    # → equation_ids without any UI-side joins. equation_id here is the
    # driving equation for action selection — eq. 4.14 / B.9.
    signal =
      Signal.new!(%{
        type: "active_inference.action",
        source: "/agent/#{state.agent_id}",
        # Issue #6: id and time are PURE functions of the inputs (a random UUID and the wall
        # clock made two identical cmd/2 calls differ). The time is logical (epoch + tick);
        # real timestamps are applied downstream by the dispatcher / event log.
        id:
          "act-" <>
            Integer.to_string(
              :erlang.phash2(
                {state.agent_id, Map.get(state, :bundle_id), packet.t, packet.action},
                4_294_967_296
              ),
              16
            ),
        time: DateTime.from_unix!(max(packet.t, 0)) |> DateTime.to_iso8601(),
        data: %{
          action: packet.action,
          t: packet.t,
          agent_id: packet.agent_id,
          equation_id: "eq_4_14_policy_posterior",
          spec_id: state.spec_id,
          bundle_id: state.bundle_id,
          family_id: state.family_id,
          verification_status: state.verification_status,
          policy_posterior: state.policy_posterior,
          f: state.last_f,
          g: state.last_g,
          best_policy_index: state.last_policy_best_idx
        }
      })

    directive =
      case dispatch do
        nil -> %Directive.Emit{signal: signal}
        d -> %Directive.Emit{signal: signal, dispatch: d}
      end

    {:ok, new_state, directive}
  end
end
