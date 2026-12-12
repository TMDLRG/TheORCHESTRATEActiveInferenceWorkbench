defmodule AgentPlane.Actions.ContinuousStep do
  @moduledoc """
  Jido action: single step of a continuous-time active-inference agent.
  G4 (RUNTIME_GAPS.md) -- cookbook recipes that teach continuous-time
  inference (generalised coordinates) use this.

  Like the discrete-time `Actions.Perceive`, this action does not reach
  into the world plane -- the observation `y` is passed in.  Callers
  (cookbook recipe harnesses, tests) sample their
  `WorldPlane.ContinuousWorlds.t()` and pass the scalar observation
  through.  This preserves the Markov-blanket invariant (CLAUDE.md).
  """

  use Jido.Action,
    name: "continuous_step",
    description:
      "One continuous-time inference step (generalised coordinates; 1 state, 1 sensor, 2 orders).",
    schema: [
      y: [type: :float, required: true, doc: "observation sampled from the world"],
      t: [type: :float, required: true],
      dt: [type: :float, default: 0.05, doc: "integration step"],
      # Issue #106: nil means "carry the filter state": use context.state's x / v
      # from the previous tick, falling back to 0.0 only on the very first tick.
      x: [type: {:or, [:float, nil]}, default: nil],
      v: [type: {:or, [:float, nil]}, default: nil],
      dy: [type: {:or, [:float, nil]}, default: nil, doc: "observed derivative y' (optional)"],
      pi_s: [type: :float, default: 10.0],
      pi_f: [type: :float, default: 1.0],
      kappa: [type: :float, default: 0.5]
    ]

  alias AgentPlane.Skills.GeneralizedFilter

  @impl true
  def run(
        %{
          y: y,
          t: t,
          dt: dt,
          x: x,
          v: v,
          pi_s: pi_s,
          pi_f: pi_f,
          kappa: kappa
        } = params,
        ctx
      ) do
    if dt > 0.0 do
      step(ctx, Map.get(params, :dy), y, t, dt, x, v, pi_s, pi_f, kappa)
    else
      # Issue #106: dt <= 0 used to be accepted (time ran backwards).
      {:error,
       Jido.Error.validation_error("continuous_step: dt must be > 0, got #{dt}", kind: :config)}
    end
  end

  defp step(ctx, dy, y, t, dt, x, v, pi_s, pi_f, kappa) do
    carried = Map.get(ctx, :state) || %{}
    x = x || Map.get(carried, :x) || 0.0
    v = v || Map.get(carried, :v) || 0.0

    # Issue #58: with no explicit dy, difference the observation against the previous
    # tick's y (carried in state) so the order-1 sensory term is actually used.
    dy =
      cond do
        not is_nil(dy) -> dy
        is_number(Map.get(carried, :y)) -> (y - Map.get(carried, :y)) / dt
        true -> nil
      end

    {:ok, filter_result} =
      GeneralizedFilter.run(
        %{
          y: y,
          x: x,
          v: v,
          pi_s: pi_s,
          pi_f: pi_f,
          kappa: kappa,
          dt: dt,
          dy: dy,
          f_prior: 0.0
        },
        %{}
      )

    {:ok,
     %{
       t: t + dt,
       y: y,
       x: filter_result.x,
       v: filter_result.v,
       err_sensor: filter_result.err_sensor,
       err_dynamics: filter_result.err_dynamics,
       f: filter_result.f
     }}
  end
end
