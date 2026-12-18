defmodule WorkbenchWeb.GuideLive.Labs do
  @moduledoc "C7 -- labs guide for Workbench labs and standalone simulators."
  use WorkbenchWeb, :live_view

  @workbench_labs [
    %{
      slug: "birdsong-call-response",
      name: "Birdsong Call-Response",
      route: "/labs/birdsong-call-response",
      tier: 4,
      blurb:
        "Teach a motif songbook, infer hidden call causes, evaluate response policies, and render a real WAV response.",
      proof:
        "Native Jido Perceive -> Plan -> Act, ActiveInferenceCore F/G/q(pi), Dirichlet songbook learning."
    },
    %{
      slug: "meadow",
      name: "Bird Meadow",
      route: "/labs/meadow",
      tier: 4,
      blurb:
        "Multi-agent bird world with token hearing, singing, per-bird beliefs, and meadow telemetry.",
      proof: "Separate MeadowEpisode, BirdMeadow generative process, and meadow bundle builder."
    }
  ]

  @labs [
    %{
      slug: "bayes",
      name: "BayesChips",
      route: "/learninglabs/BayesChips.html",
      tier: 1,
      blurb: "Single-step Bayes on a chip world.  Prior * likelihood -> posterior, visualised.",
      book: "Ch 2",
      coach: "aif-lab-bayes"
    },
    %{
      slug: "pomdp",
      name: "POMDP Machine",
      route: "/learninglabs/active_inference_pomdp_machine.html",
      tier: 3,
      blurb: "Belief updating under partial observability; A and B matrices on sliders.",
      book: "Ch 4 / Ch 7",
      coach: "aif-lab-pomdp"
    },
    %{
      slug: "forge",
      name: "Free Energy Forge",
      route: "/learninglabs/free_energy_forge_eq419.html",
      tier: 3,
      blurb: "Eq 4.19 live: set prior, likelihood, q(s) and watch each term of F move.",
      book: "Ch 4 / Ch 8",
      coach: "aif-lab-forge"
    },
    %{
      slug: "tower",
      name: "Laplace Tower",
      route: "/learninglabs/laplace_tower_predictive_coding_builder.html",
      tier: 4,
      blurb: "Multi-level predictive coding.  Top-down predictions meet bottom-up errors.",
      book: "Ch 5 / Ch 8",
      coach: "aif-lab-tower"
    },
    %{
      slug: "anatomy",
      name: "Anatomy Studio",
      route: "/learninglabs/anatomy_of_inference_studio.html",
      tier: 3,
      blurb: "Figure 5.5 live: state, prediction, error, precision -- labelled microcircuit.",
      book: "Ch 5 / Ch 9",
      coach: "aif-lab-anatomy"
    },
    %{
      slug: "atlas",
      name: "Cortical Atlas",
      route: "/learninglabs/active_inference_atlas_educational_sim.html",
      tier: 4,
      blurb: "Neuromodulator sliders -> precision -> behavioural consequence.",
      book: "Ch 5 / Ch 10",
      coach: "aif-lab-atlas"
    },
    %{
      slug: "frog",
      name: "Jumping Frog",
      route: "/learninglabs/jumping_frog_generative_model_lab.html",
      tier: 3,
      blurb: "Multi-modal inference: two observation channels, one posterior.",
      book: "Ch 2 / Ch 3",
      coach: "aif-lab-frog"
    }
  ]

  # The eight concept-building modules (#47: they were served but linked from no page).
  @cbt_modules [
    {1, "Surprise", "cbt_module_01_surprise.html"},
    {2, "The wall", "cbt_module_02_the_wall.html"},
    {3, "A belief is a position", "cbt_module_03_belief_position.html"},
    {4, "Free energy", "cbt_module_04_free_energy.html"},
    {5, "The landscape", "cbt_module_05_the_landscape.html"},
    {6, "The floor you cannot cross", "cbt_module_06_the_floor.html"},
    {7, "Minimize free energy", "cbt_module_07_minimize_f.html"},
    {8, "Scale to a brain", "cbt_module_08_scale_to_a_brain.html"}
  ]

  @doc "The CBT modules listed on this page: `{number, title, file}`."
  @spec cbt_modules() :: [{pos_integer(), String.t(), String.t()}]
  def cbt_modules, do: @cbt_modules

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Labs guide",
       workbench_labs: @workbench_labs,
       labs: @labs,
       cbt_modules: @cbt_modules,
       qwen_page_type: :guide,
       qwen_page_key: "labs",
       qwen_page_title: "Labs guide"
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <p><.link navigate={~p"/guide"}>&larr; Guide</.link></p>
    <h1>Labs guide -- Workbench labs and hands-on simulators</h1>
    <p style="color:#9cb0d6;max-width:900px;">
      Workbench labs are native Phoenix LiveViews backed by Jido Active Inference
      episodes. Standalone simulators are static teaching labs under
      <code class="inline">priv/static/learninglabs/</code>.
    </p>

    <h2>Workbench Labs</h2>
    <div class="grid-2">
      <%= for lab <- @workbench_labs do %>
        <div class="card">
          <h2><%= lab.name %>
            <span class="tag verified" style="font-size:11px;">Level <%= lab.tier %></span>
          </h2>
          <p><%= lab.blurb %></p>
          <ul style="font-size:13px;">
            <li><strong>Launch:</strong> <a href={lab.route}><%= lab.route %></a></li>
            <li><strong>Evidence shown:</strong> <%= lab.proof %></li>
          </ul>
          <a href={lab.route} class="btn primary">Open lab -></a>
        </div>
      <% end %>
    </div>

    <h2>Standalone Learning Simulators</h2>
    <p style="color:#9cb0d6;max-width:900px;">
      Each simulator supports <code class="inline">?path=kid|real|equation|derivation</code>
      and <code class="inline">?beat=N</code> for deep-link storytelling. Every
      simulator has a dedicated coach agent (<code class="inline">aif-lab-<em>slug</em></code>)
      reachable via LibreChat.
    </p>

    <div class="grid-2">
      <%= for lab <- @labs do %>
        <div class="card">
          <h2><%= lab.name %>
            <span class="tag general" style="font-size:11px;">Level <%= lab.tier %></span>
          </h2>
          <p><%= lab.blurb %></p>
          <ul style="font-size:13px;">
            <li><strong>Launch:</strong> <a href={lab.route}><%= lab.route %></a></li>
            <li><strong>Book anchor:</strong> <%= lab.book %></li>
            <li><strong>Coach agent:</strong> <code class="inline"><%= lab.coach %></code></li>
          </ul>
          <p style="font-size:12px;color:#9cb0d6;">
            Try <code class="inline"><%= lab.route %>?path=real</code> or any other path to reshape the explanation.
          </p>
        </div>
      <% end %>
    </div>

    <h2>Concept-building modules (CBT 1-8)</h2>
    <p style="color:#9cb0d6;max-width:900px;">
      Eight short standalone modules that build free energy up from surprise, one step
      per module. Each has a plain thread plus optional boxes for the four registers
      (picture it, try it by hand, go deeper, see it in the running system). They run
      in the browser, with no account and no network.
    </p>
    <ol style="font-size:14px;">
      <%= for {n, title, file} <- @cbt_modules do %>
        <li value={n}><a href={"/learninglabs/" <> file}>Module <%= n %>: <%= title %></a></li>
      <% end %>
    </ol>

    <p>
      <.link navigate={~p"/learn"} class="btn primary">Open Learn hub &rarr;</.link>
      <.link navigate={~p"/guide/chat"} class="btn">Chat with a lab coach &rarr;</.link>
    </p>
    """
  end
end
