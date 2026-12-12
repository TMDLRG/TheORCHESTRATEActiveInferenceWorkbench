defmodule WorldModels.Spec.BlockSchemaMatrixTest do
  use ExUnit.Case, async: true

  alias WorldModels.Spec.BlockSchema

  @moduletag issue: [75]

  test "every schema validates its own defaults without errors" do
    assert map_size(BlockSchema.all()) > 0

    for {type, _schema} <- BlockSchema.all() do
      {vals, errs} = BlockSchema.validate(type, %{})
      assert errs == %{}, "#{type}: defaults rejected: #{inspect(errs)}"
      assert vals == BlockSchema.defaults(type)
    end
  end

  test "numeric bounds and bad types are reported per field, with the default kept" do
    {type, field} =
      Enum.find_value(BlockSchema.all(), fn {t, %{fields: fs}} ->
        f =
          Enum.find(
            fs,
            &(&1.type == :integer and Map.has_key?(&1, :min) and Map.has_key?(&1, :max))
          )

        f && {t, f}
      end)

    name = to_string(field.name)

    {_, errs} = BlockSchema.validate(type, %{name => field.min - 1})
    assert errs[name] =~ "≥"

    {_, errs} = BlockSchema.validate(type, %{name => field.max + 1})
    assert errs[name] =~ "≤"

    {vals, errs} = BlockSchema.validate(type, %{name => "not a number"})
    assert errs[name]
    assert vals[name] == field.default

    # numeric strings (form input) are coerced
    {vals, errs} = BlockSchema.validate(type, %{name => Integer.to_string(field.min)})
    assert errs == %{}
    assert vals[name] == field.min
  end

  test "unknown node types and non-map params pass through untouched" do
    assert BlockSchema.validate("no_such_block", %{"x" => 1}) == {%{"x" => 1}, %{}}
    assert BlockSchema.validate("bundle", :nope) == {%{}, %{}}
    assert BlockSchema.fetch("no_such_block") == nil
    assert BlockSchema.defaults("no_such_block") == %{}
  end
end
