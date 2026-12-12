defmodule WorkbenchWeb.GuideLive.Tutorial do
  @moduledoc """
  Build-your-first-agent tutorial — walks a newcomer through assembling
  L1 (Hello POMDP) in the Builder canvas without writing code.
  """
  use WorkbenchWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Build your first agent",
       step: 1,
       qwen_page_type: :guide,
       qwen_page_key: "tutorial",
       qwen_page_title: "Build your first agent"
     )}
  end

  @impl true
  def handle_event("goto", %{"step" => step}, socket) do
    # Issues #134, #225: a malformed step of any type is ignored, not a crash.
    case WorkbenchWeb.Params.int_in_range(step, 1, 6) do
      {:ok, n} -> {:noreply, assign(socket, step: n)}
      :error -> {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <h1>Build your first active-inference agent</h1>
    <p style="color:#9cb0d6;max-width:780px;">
      In ten minutes you'll assemble the canonical POMDP loop — A, B, C, D, perceive,
      plan, act — and run it in a 3×3 maze. No code: every part is a block you add to
      the canvas.
    </p>

    <nav class="tutorial-nav" aria-label="Tutorial steps">
      <%= for s <- 1..6 do %>
        <button class={"btn " <> if s == @step, do: "primary", else: ""}
                aria-current={s == @step && "step"}
                phx-click="goto" phx-value-step={s}>
          <%= step_label(s) %>
        </button>
      <% end %>
    </nav>

    <div class="card">
      <%= render_step(assigns) %>
    </div>

    <div class="card">
      <h3>Shortcut — skip the tutorial</h3>
      <p>
        The L1 example ships with the same loop already built. If you'd rather jump in:
      </p>
      <.link navigate={~p"/guide/examples/l1-hello-pomdp"} class="btn">Open L1 walkthrough →</.link>
      <.link navigate={~p"/builder/new"} class="btn">Open Builder →</.link>
    </div>

    <style>
      .tutorial-nav {
        display: flex; gap: 8px; margin: 12px 0; flex-wrap: wrap;
      }
      .tutorial-nav .btn { font-size: 12px; }
    </style>
    """
  end

  # What the reader builds. The steps are rendered from this, and the regression
  # test builds it in the real Builder (issue #134).
  @matrices [
    {"likelihood_matrix", "A", "how hidden states produce observations"},
    {"transition_matrix", "B", "how each action changes the state"},
    {"preference_vector", "C", "which observations the agent prefers"},
    {"prior_vector", "D", "where the agent believes it starts"}
  ]

  @wires [
    {"likelihood_matrix", "A", "bundle_assembler", "A"},
    {"transition_matrix", "B", "bundle_assembler", "B"},
    {"preference_vector", "C", "bundle_assembler", "C"},
    {"prior_vector", "D", "bundle_assembler", "D"},
    {"bundle_assembler", "bundle", "perceive", "bundle"},
    {"bundle_assembler", "bundle", "plan", "bundle"},
    {"perceive", "beliefs", "plan", "beliefs"},
    {"plan", "action", "act", "action"}
  ]

  @doc "The wires the tutorial tells the reader to make: `{from, port, to, port}`."
  @spec wires() :: [{String.t(), String.t(), String.t(), String.t()}]
  def wires, do: @wires

  defp step_label(1), do: "1. Open the Builder"
  defp step_label(2), do: "2. Add the matrices"
  defp step_label(3), do: "3. Wire the bundle"
  defp step_label(4), do: "4. Add Perceive/Plan/Act"
  defp step_label(5), do: "5. Save & Instantiate"
  defp step_label(6), do: "6. Run and watch"

  defp render_step(%{step: step} = assigns) do
    {model, loop} = Enum.split(@wires, 4)
    assigns = assign(assigns, matrices: @matrices, model_wires: model, loop_wires: loop)

    case step do
      1 ->
        ~H"""
        <h2>Step 1 — Open the Builder</h2>
        <ol>
          <li>Open the <.link navigate={~p"/builder/new"}>Builder</.link> in a second tab.</li>
          <li>Under the canvas, next to <strong>Save</strong>, set <strong>World</strong> to the tiny open goal maze.</li>
        </ol>
        <p>That maze is a 3×3 corridor: small on purpose, so you can check every step.</p>
        <p><strong>Why it matters:</strong> the world fixes how many states and observations there are. A, B, C and D are sized for the chosen world when you Instantiate.</p>
        """

      2 ->
        ~H"""
        <h2>Step 2 — Add the matrices</h2>
        <p>In the palette, under "Generative model", add these four blocks. Drag each one to the canvas or press its <strong>Add</strong> button:</p>
        <ul>
          <li :for={{type, slot, why} <- @matrices}>
            <code class="inline"><%= type %></code> (<%= slot %>) — <%= why %>.
          </li>
        </ul>
        <p>Leave their settings alone. The defaults build the correct matrices for your world. To use your own numbers, click a block and type them as JSON in the Inspector on the right.</p>
        <p><strong>Why four blocks?</strong> A POMDP generative model is A, B, C and D (plus an optional habit prior E).</p>
        """

      3 ->
        ~H"""
        <h2>Step 3 — Wire the bundle</h2>
        <p>Add a <code class="inline">bundle_assembler</code> block. Drag from an output dot to an input dot, or use the "Connect blocks" form under the canvas, to make these wires:</p>
        <.wire_list wires={@model_wires} />
        <p>The canvas header counts problems while the model is incomplete. The list under the canvas names each one.</p>
        """

      4 ->
        ~H"""
        <h2>Step 4 — Add Perceive, Plan, Act</h2>
        <p>Add <code class="inline">perceive</code>, <code class="inline">plan</code> and <code class="inline">act</code>, and make these wires:</p>
        <.wire_list wires={@loop_wires} />
        <ul>
          <li><code class="inline">perceive</code> updates the beliefs (eq 4.13). Its <code class="inline">obs</code> input comes from the world, so it stays unwired.</li>
          <li><code class="inline">plan</code> scores the policies and picks an action (eq 4.14).</li>
          <li><code class="inline">act</code> sends that action to the world.</li>
        </ul>
        <p>The canvas header should now say <strong>topology ok</strong>.</p>
        """

      5 ->
        ~H"""
        <h2>Step 5 — Save and Instantiate</h2>
        <ol>
          <li>Press <strong>Save</strong>. The Builder stores the composition as a spec and shows its id and hash.</li>
          <li>Press <strong>Instantiate</strong>. The server builds the matrices for your world, starts the agent, and opens its page in Glass.</li>
        </ol>
        <p>Instantiate starts the <em>agent only</em>. It is alive but has no world yet, so nothing happens until you start a run in step 6.</p>
        """

      6 ->
        ~H"""
        <h2>Step 6 — Run and watch</h2>
        <ol>
          <li>Open <.link navigate={~p"/studio/new"}>Studio → New run</.link> and choose "Attach existing agent".</li>
          <li>Pick your agent (its name is the spec id) and the tiny open goal maze. The compatibility check should pass.</li>
          <li>Start the run, then press <strong>Step</strong> and watch the beliefs and the agent move.</li>
          <li>Open the agent in <.link navigate={~p"/glass"}>Glass</.link> to see each signal and the equation behind it.</li>
        </ol>
        <h3>No time to build?</h3>
        <p>The same loop ships as the L1 example:</p>
        <.link
          navigate={~p"/labs/run?spec_id=example-l1-hello-pomdp&world_id=tiny_open_goal"}
          class="btn primary">
          Open L1 in Labs →
        </.link>
        <h3>Next</h3>
        <p>Four more examples cover epistemic drive, sophisticated planning, Dirichlet learning, and hierarchical composition:</p>
        <.link navigate={~p"/guide/examples"} class="btn primary">See the capability gradient →</.link>
        """
    end
  end

  attr :wires, :list, required: true

  defp wire_list(assigns) do
    ~H"""
    <ul>
      <li :for={{from, out, to, input} <- @wires}>
        <code class="inline"><%= from %> · <%= out %></code> → <code class="inline"><%= to %> · <%= input %></code>
      </li>
    </ul>
    """
  end
end
