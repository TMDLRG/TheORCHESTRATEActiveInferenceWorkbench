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
         style={@tile != :wall && "background: rgba(52,211,153,#{@alpha});font-size:9px;color:#{text_colour(@alpha)};"}>
      <%= if @tile != :wall and @p >= 0.01, do: round(@p * 100) %>
    </div>
    """
  end

  @green {52, 211, 153}

  @doc """
  Black or white, whichever reads better on the heatmap's green at `alpha` over
  the black grid. One of the two always has a contrast of at least 4.5 (issue #270).
  """
  @spec text_colour(number()) :: String.t()
  def text_colour(alpha) do
    {r, g, b} = @green
    l = 0.2126 * linear(r * alpha) + 0.7152 * linear(g * alpha) + 0.0722 * linear(b * alpha)
    if (l + 0.05) / 0.05 > 1.05 / (l + 0.05), do: "#000", else: "#fff"
  end

  defp linear(channel) do
    c = channel / 255
    if c <= 0.04045, do: c / 12.92, else: :math.pow((c + 0.055) / 1.055, 2.4)
  end

  @doc "Text alternative of the maze."
  @spec describe_maze(map(), term()) :: String.t()
  def describe_maze(maze, pos) do
    "Maze #{maze.name}, #{maze.width} by #{maze.height} tiles. " <>
      "Agent at #{place(pos)}, goal at #{place(maze.goal)}. Open tiles: " <>
      Enum.map_join(0..(maze.height - 1), "", &open_tiles(maze, &1)) <>
      "all others are walls."
  end

  defp open_tiles(maze, row) do
    runs =
      0..(maze.width - 1)
      |> Enum.filter(&(Map.get(maze.grid, {&1, row}, :empty) != :wall))
      |> Enum.chunk_while(
        [],
        fn
          c, [prev | _] = run when c == prev + 1 -> {:cont, [c | run]}
          c, [] -> {:cont, [c]}
          c, run -> {:cont, run, [c]}
        end,
        fn run -> {:cont, run, []} end
      )
      |> Enum.reject(&(&1 == []))

    if runs == [] do
      ""
    else
      columns =
        Enum.map_join(runs, " and ", fn run ->
          case {List.last(run) + 1, hd(run) + 1} do
            {c, c} -> "#{c}"
            {from, to} -> "#{from} to #{to}"
          end
        end)

      "row #{row + 1}, columns #{columns}; "
    end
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
