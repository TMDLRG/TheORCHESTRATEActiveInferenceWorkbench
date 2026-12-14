defmodule WorkbenchWeb.RunControls do
  @moduledoc """
  What the pages that run an Episode (Labs, Studio, `/world`) share (issue #334):

    * `control/1`, a button that stays focusable while it is off. A browser takes the
      focus away from a button that becomes `disabled`, so keyboard users lost their
      place with every Step. The page's event handler must ignore a click on it.
    * `start_step/2`: the step runs in a task, so that the page still answers -- Stop
      above all -- while a deep plan computes. The result arrives in the page's
      `handle_async(:step, {:ok, {step_result, summary}}, socket)`.
  """
  use Phoenix.Component
  import Phoenix.LiveView, only: [cancel_async: 2, start_async: 3]

  alias WorkbenchWeb.Episode

  attr :event, :string, required: true
  attr :off, :boolean, default: false, doc: "nothing to do now; a click has no effect"
  attr :class, :string, default: "btn"
  attr :rest, :global
  slot :inner_block, required: true

  @doc "A run control."
  def control(assigns) do
    ~H"""
    <button
      type="button"
      class={@class}
      phx-click={@event}
      aria-disabled={if @off, do: "true", else: "false"}
      {@rest}
    ><%= render_slot(@inner_block) %></button>
    """
  end

  attr :stepping?, :boolean, required: true
  attr :auto_running?, :boolean, required: true

  @doc "Says that a single step is being computed; silent during Run."
  def step_status(assigns) do
    ~H"""
    <span role="status"><%= if @stepping? and not @auto_running?, do: "Computing the step…" %></span>
    """
  end

  @doc "Take one step of the episode `ref` in a task. Never while `stepping?`."
  @spec start_step(Phoenix.LiveView.Socket.t(), pid() | String.t()) ::
          Phoenix.LiveView.Socket.t()
  def start_step(socket, ref) do
    socket
    |> assign(stepping?: true)
    |> start_async(:step, fn ->
      {Episode.step(ref), Episode.inspect_state(ref)}
    end)
  end

  @doc """
  Stop the episode `ref`. A step in progress is given up: whoever presses Stop does not
  want its result, and the page would stand still while waiting for it.
  """
  @spec stop(Phoenix.LiveView.Socket.t(), pid() | String.t()) :: Phoenix.LiveView.Socket.t()
  def stop(socket, ref) do
    grace_ms = if socket.assigns.stepping?, do: 200
    socket = cancel_step(socket)
    # `/world` is linked to its episode: one that has to be killed would take the page along.
    with pid when is_pid(pid) <- ref, do: Process.unlink(pid)
    :ok = Episode.stop(ref, grace_ms)
    socket
  end

  @doc "Forget a step that is still being computed: its episode is stopped or replaced."
  @spec cancel_step(Phoenix.LiveView.Socket.t()) :: Phoenix.LiveView.Socket.t()
  def cancel_step(socket) do
    socket
    |> cancel_async(:step)
    |> assign(stepping?: false, reset_pending?: false)
  end
end
