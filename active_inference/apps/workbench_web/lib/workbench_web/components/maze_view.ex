defmodule WorkbenchWeb.Components.MazeView do
  @moduledoc """
  The maze grid and the belief heatmap shared by `/world`, `/labs` and
  `/studio/run` (three copies before). Each grid is one image to assistive
  technology, with a text alternative that says what a sighted reader gets from
  it (issue #170).
  """
  use Phoenix.Component

  attr :maze, :any, required: true
  attr :pos, :any, required: true

  @doc "The maze with the agent drawn at `pos`."
  def maze_view(assigns) do
    ~H"""
    <div class="maze-grid" role="img" aria-label={describe_maze(@maze, @pos)}
         style={"grid-template-columns: repeat(#{@maze.width}, 24px);"}>
      <%= for r <- 0..(@maze.height - 1), c <- 0..(@maze.width - 1) do %>
        <.cell tile={Map.get(@maze.grid, {c, r}, :empty)} agent?={@pos == {c, r}} />
      <% end %>
    </div>
    """
  end

  attr :tile, :atom, required: true
  attr :agent?, :boolean, required: true

  defp cell(assigns) do
    ~H"""
    <div class={["maze-cell", Atom.to_string(@tile), @agent? && "agent"]}>
      <%= glyph(@tile, @agent?) %>
    </div>
    """
  end

  defp glyph(_, true), do: "@"
  defp glyph(:start, _), do: "S"
  defp glyph(:goal, _), do: "G"
  defp glyph(_, _), do: ""

  attr :maze, :any, required: true
  attr :beliefs, :list, required: true

  @doc """
  Probability per tile, shaded relative to the peak so a large maze is not
  uniformly dim. Shade alone is not enough to read, so any tile with at least
  1 % also carries its percentage.
  """
  def belief_heatmap(assigns) do
    peak = assigns.beliefs |> Enum.max(fn -> 0.0 end) |> max(1.0e-6)
    assigns = assign(assigns, :peak, peak)

    ~H"""
    <div class="maze-grid" role="img" aria-label={describe_beliefs(@maze, @beliefs)}
         style={"grid-template-columns: repeat(#{@maze.width}, 24px);"}>
      <%= for r <- 0..(@maze.height - 1), c <- 0..(@maze.width - 1) do %>
        <.belief_cell
          p={Enum.at(@beliefs, r * @maze.width + c, 0.0)}
          peak={@peak}
          tile={Map.get(@maze.grid, {c, r}, :empty)} />
      <% end %>
    </div>
    """
  end

  attr :p, :float, required: true
  attr :peak, :float, required: true
  attr :tile, :atom, required: true

  defp belief_cell(assigns) do
    alpha = (assigns.p / assigns.peak) |> max(0.04) |> min(1.0)
    assigns = assign(assigns, :alpha, Float.round(alpha * 1.0, 2))

    ~H"""
    <div class={["maze-cell", Atom.to_string(@tile)]} title={percent(@p)}
         style={@tile != :wall && "background: rgba(52,211,153,#{@alpha});font-size:9px;color:#{belief_text_color(@alpha)};"}>
      <%= if @tile != :wall and @p >= 0.01, do: round(@p * 100) %>
    </div>
    """
  end

  @doc "Text alternative of the maze."
  @spec describe_maze(map(), term()) :: String.t()
  def describe_maze(maze, pos) do
    "Maze #{maze.name}, #{maze.width} by #{maze.height} tiles. " <>
      "Agent at #{place(pos)}, goal at #{place(maze.goal)}. " <> describe_walls(maze)
  end

  @doc "Text alternative of the walls (all of them up to 16, then a count)."
  @spec describe_walls(map()) :: String.t()
  def describe_walls(maze) do
    walls =
      for r <- 0..(maze.height - 1),
          c <- 0..(maze.width - 1),
          Map.get(maze.grid, {c, r}, :empty) == :wall,
          do: {c, r}

    case walls do
      [] ->
        "No walls."

      _ ->
        {shown, rest} = Enum.split(walls, 16)
        listed = Enum.map_join(shown, "; ", fn {c, r} -> "column #{c + 1}, row #{r + 1}" end)
        more = if rest == [], do: "", else: " and #{length(rest)} more"
        "#{length(walls)} walls: #{listed}#{more}."
    end
  end

  # Label colour for a belief tile of the given opacity: whichever of near-black
  # and white has the higher WCAG contrast against the tile (the green blended
  # over the empty-tile background), so 9 px text stays >= 4.5:1 for every alpha.
  @doc "Label colour (black or white) with the higher contrast at tile opacity `alpha`."
  @spec belief_text_color(float()) :: String.t()
  def belief_text_color(alpha) do
    bg = belief_background(alpha)
    if contrast(bg, {0, 0, 0}) >= contrast(bg, {255, 255, 255}), do: "#000000", else: "#ffffff"
  end

  @doc "Contrast ratio the belief label gets at `alpha` (used by tests)."
  @spec belief_contrast(float()) :: float()
  def belief_contrast(alpha) do
    bg = belief_background(alpha)
    fg = if belief_text_color(alpha) == "#000000", do: {0, 0, 0}, else: {255, 255, 255}
    contrast(bg, fg)
  end

  # rgba(52,211,153,alpha) over the empty tile colour #0f1a34
  defp belief_background(alpha) do
    {r, g, b} = {52, 211, 153}
    {br, bg, bb} = {0x0F, 0x1A, 0x34}
    {blend(r, br, alpha), blend(g, bg, alpha), blend(b, bb, alpha)}
  end

  defp blend(fg, bg, a), do: round(fg * a + bg * (1 - a))

  defp luminance({r, g, b}) do
    [rl, gl, bl] =
      Enum.map([r, g, b], fn v ->
        s = v / 255
        if s <= 0.03928, do: s / 12.92, else: :math.pow((s + 0.055) / 1.055, 2.4)
      end)

    0.2126 * rl + 0.7152 * gl + 0.0722 * bl
  end

  defp contrast(a, b) do
    {l1, l2} = {luminance(a), luminance(b)}
    (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
  end

  @doc "Text alternative of the heatmap: the three most likely tiles."
  @spec describe_beliefs(map(), [number()]) :: String.t()
  def describe_beliefs(_maze, []), do: "No beliefs yet."

  def describe_beliefs(maze, beliefs) do
    top =
      beliefs
      |> Enum.with_index()
      |> Enum.sort_by(&elem(&1, 0), :desc)
      |> Enum.take(3)
      |> Enum.filter(fn {p, _} -> p >= 0.01 end)
      |> Enum.map_join("; ", fn {p, i} ->
        "#{place({rem(i, maze.width), div(i, maze.width)})} #{percent(p)}"
      end)

    "Where the agent believes it is: " <> top <> "."
  end

  defp place({c, r}), do: "column #{c + 1}, row #{r + 1}"
  defp place(_), do: "an unknown tile"

  defp percent(p), do: "#{Float.round(p * 100.0, 1)}%"
end
