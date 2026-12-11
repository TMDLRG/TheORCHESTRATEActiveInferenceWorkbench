defmodule WorkbenchWeb.SafeAtom do
  @moduledoc """
  Request data must never create atoms (the atom table is never garbage
  collected; issue #21). Use these helpers instead of `String.to_atom/1`.
  """

  @paths ~w(kid real equation derivation)

  @doc "Learning-path tier from untrusted input; unknown values fall back to `:real`."
  @spec path(term()) :: :kid | :real | :equation | :derivation
  def path(v) when is_atom(v) and v in [:kid, :real, :equation, :derivation], do: v
  def path(v) when is_binary(v) and v in @paths, do: String.to_existing_atom(v)
  def path(_), do: :real

  @doc """
  The member of `allowed` whose string form equals `s`, or `nil` (issue #97).
  Compares strings, so it never creates an atom, raises, or accepts an atom
  that merely happens to exist.
  """
  @spec pick(term(), [atom()]) :: atom() | nil
  def pick(s, allowed) when is_binary(s), do: Enum.find(allowed, &(Atom.to_string(&1) == s))
  def pick(_s, _allowed), do: nil

  @doc "Existing atom for `s`, or `nil` when no such atom exists. Never creates one."
  @spec existing(term()) :: atom() | nil
  def existing(s) when is_binary(s) do
    String.to_existing_atom(s)
  rescue
    ArgumentError -> nil
  end

  def existing(a) when is_atom(a), do: a
  def existing(_), do: nil
end
