defmodule WorkbenchWeb.Book.FigureDescriptions do
  @moduledoc """
  What the book's figures show, for readers who cannot see them (issue #334).

  Written for this suite from the diagrams themselves; never the book's captions or
  prose (see BOOK_SOURCES.md). `short` is the image's `alt`, `text` the full account.
  """

  @figures %{
    "1.1" => %{
      short: "A loop between a head and a globe: observations one way, actions the other.",
      text:
        "A head stands for the agent and a globe for the world. One arrow runs from the globe to the head and is labelled observation; the other runs back from the head to the globe and is labelled action. Together they close a circle."
    },
    "2.1" => %{
      short: "Bar charts of a belief about frog or apple, before and after seeing a jump.",
      text:
        "Beforehand the belief is 0.1 for frog and 0.9 for apple. The likelihood charts say that a frog jumps with probability 0.81 and stays still with 0.19, while an apple jumps with 0.01 and stays still with 0.99. After a jump is seen the belief is reversed: 0.9 for frog and 0.1 for apple. A bracket groups the prior and the likelihood as the generative model."
    },
    "2.2" => %{
      short: "Two overlapping boxes, the model and the process, which share the observation y.",
      text:
        "The box for the generative process holds the true state x*, which produces the observation y and is changed by the action u. The box for the generative model holds the hidden state x that the agent supposes to be the cause of y. Only y lies in both. It reaches a head, where the state is inferred, and the head acts on the process through u."
    },
    "3.1" => %{
      short:
        "External and internal states, linked only through sensory and active states between them.",
      text:
        "Four ovals, each with an equation that gives its rate of change as a flow plus noise. External states, with a globe behind them, are at one side and internal states, with a brain behind them, at the other. Sensory and active states lie between and are bracketed as the blanket, b = (u, y). Arrows join external with sensory, sensory with internal, internal with active, active with external, and sensory with active. None joins external and internal directly, and each side's equation leaves out the other side's states."
    },
    "4.1" => %{
      short: "A logarithm curve with a chord that lies below it.",
      text:
        "The curve of ln x bends downwards. Two points on it, at x1 and x2, are joined by a straight line, and their average E[x] is marked between them. At that average the curve, ln E[x], is higher than the line, E[ln x]. So the logarithm of an average is at least the average of the logarithms."
    },
    "4.2" => %{
      short: "Four small graphical models with their probability factors.",
      text:
        "Circles are variables and squares are the factors that join them. First: x with the prior P(x) generates y through P(y | x). Second: y has two causes, x and z, each with its own prior. Third: one cause x generates two outcomes, y and w. Fourth: a chain in which v generates x and x generates y."
    },
    "4.5" => %{
      short: "The same wave approximated around one point by a constant, a line and a parabola.",
      text:
        "Three plots show one wavy curve and a point x0 on it. In the first the approximation is a flat line through that point, in the second a sloping line that touches the curve there, and in the third a parabola that also follows its bend. Each added term stays close to the curve over a longer stretch, and all of them drift away further out."
    },
    "5.1" => %{
      short:
        "Three columns of the cortical layers: cell types, predictive coding, and discrete states.",
      text:
        "Each column runs from layer I at the top to layer VI at the bottom. The left one shows cells: superficial pyramidal, spiny stellate, inhibitory and deep pyramidal. Signals from the thalamus and lower areas enter at layer IV, those from higher areas at layers II and IV; outputs go to higher areas and, from the deep layers, to basal ganglia, thalamus and spinal cord. The middle column puts expectations (μ) and prediction errors (ε) in the same places. The right one puts there the variables of a discrete model: states (s), their errors (ε), outcomes (o) and the terms that lead to the expected free energy (G)."
    },
    "5.5" => %{
      short:
        "Three linked brain diagrams: two discrete levels above a continuous level for movement.",
      text:
        "Level 3, the highest, and level 2 are decision models: in each, habits (E) and goals (G) feed the planning of policies (π), weighted by a precision (γ) and placed in subcortical structures. Level 3 sends predictions to level 2. Level 2 in turn drives level 1, a continuous model, whose prediction errors travel to the spinal cord and become movement."
    },
    "6.1" => %{
      short:
        "The generative process and the generative model on either side of a Markov blanket.",
      text:
        "External states, on the left, belong to the generative process. Internal states, on the right, go with the generative model. Between them lies the blanket of sensory and active states. Every path from one side to the other goes through the blanket: external states show themselves in sensory states, and internal states reach the world through active ones."
    },
    "6.2" => %{
      short: "One hidden cause, a jumping frog, at the hub of predictions for several senses.",
      text:
        "The hypothesis of a jumping frog is in the centre. Spokes lead to what it predicts for seeing, hearing, touch and the inner sense of the body, and each prediction ends at its own sensation on a dotted circle. An action, touching, changes what is felt and what is seen."
    },
    "7.1" => %{
      short: "A hidden Markov model over three time steps.",
      text:
        "Three hidden states in a row, for the times τ-1, τ and τ+1. The prior D leads to the first state, and the transition matrix B leads from each state to the next. Below every state the likelihood matrix A leads to the outcome observed at that time. A legend names the symbols."
    },
    "7.2" => %{
      short:
        "Four plots of a listener's beliefs, prediction errors and heard notes over five steps.",
      text:
        "One plot traces the beliefs as they change during the five time steps. A grid shows the note that is inferred for each step: nearly certain throughout, except for the third, which is shared between two pitches. A third plot shows prediction errors that jump at every step and then die away. The last shows the notes that were heard; the third has the same pitch as the second."
    },
    "7.5" => %{
      short: "A T-maze with a rat, and the two likelihood matrices that describe it.",
      text:
        "The rat is in the stem of the T. A cue is at the foot of the stem and an outcome at the end of each arm. Matrix A1 gives what is seen of the location: every place has its own outcome, and at the cue the outcome tells which context holds. Matrix A2 gives the reward outcome; in the arms it is likely or unlikely, 98 % or 2 %, according to whether the arm fits the context."
    },
    "8.1" => %{
      short:
        "A movement: the model expects a point at a target, and a reflex makes it come true.",
      text:
        "In the model the point x is pulled towards the target v. In the process the action u moves the real point, which gives the sensory signal y. In the spinal cord y is compared with what the model predicted. The difference, ε, drives the action, so the limb moves until the prediction holds."
    },
    "8.3" => %{
      short: "Simulations of eye-blink conditioning and of handwriting.",
      text:
        "The left column is conditioning: expectations follow the conditioned stimulus, which peaks at about time 50, and the unconditioned one at about 80, and the blink comes at the time of the second. The right column is handwriting: expectations become active in turn, again and again, and drive two oscillating movements. Drawn against each other these give a looping line that looks like writing."
    },
    "9.1" => %{
      short: "The subject's own model nested inside the experimenter's model of the subject.",
      text:
        "The outer box is the experimenter's, objective, model; the inner box is the subjective decision model (POMDP) that the subject is supposed to use. Stimuli õ enter from the left. Parameters θ, with a prior of their own, set up the inner model. Its result, below, is the behaviour ũ that the experimenter observes."
    },
    "9.2" => %{
      short: "Six steps from behavioural data to a comparison between groups.",
      text:
        "The steps follow each other: collect data, with a T-maze as the example; write the task as a POMDP; define the likelihood of the observed behaviour; set prior beliefs over the parameters; invert the model to estimate them; and analyse the estimates at the group level (PEB), shown as a bar chart."
    }
  }

  @doc "`%{short: alt_text, text: description}` of a figure by its number, or `nil`."
  @spec get(String.t()) :: %{short: String.t(), text: String.t()} | nil
  def get(number), do: Map.get(@figures, number)
end
