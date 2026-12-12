defmodule WorldModels.Spec.BlockSchemaTest do
  use ExUnit.Case, async: true
  alias WorldModels.Spec.BlockSchema

  test "defaults/1 returns string-keyed defaults, empty for unknown types" do
    assert %{"temperature" => 0.5} = BlockSchema.defaults("plan")
    assert BlockSchema.defaults("nope") == %{}
  end

  test "validate/2 coerces numeric strings and applies defaults" do
    assert {%{"temperature" => 2.0}, errs} = BlockSchema.validate("plan", %{"temperature" => "2"})
    assert errs == %{}
    assert {%{"temperature" => 0.5}, %{}} = BlockSchema.validate("plan", %{})
  end

  test "validate/2 reports bound violations and non-numeric input per field" do
    assert {_ok, %{"temperature" => _}} = BlockSchema.validate("plan", %{"temperature" => "100"})
    assert {_ok, %{"temperature" => _}} = BlockSchema.validate("plan", %{"temperature" => "0"})

    assert {%{"temperature" => 0.5}, %{"temperature" => "expected number"}} =
             BlockSchema.validate("plan", %{"temperature" => "hot"})
  end

  test "bounds are inclusive at the edges" do
    assert {_, %{}} = BlockSchema.validate("plan", %{"temperature" => 0.01})
    assert {_, %{}} = BlockSchema.validate("plan", %{"temperature" => 10.0})
  end

  test "unknown node types and non-map params fall through without raising" do
    assert {%{"x" => 1}, %{}} = BlockSchema.validate("nope", %{"x" => 1})
    assert {%{}, %{}} = BlockSchema.validate("plan", :not_a_map)
  end

  test "every schema field declares a default that itself validates" do
    for {type, %{fields: fields}} <- BlockSchema.all(), f <- fields do
      assert {_, errs} = BlockSchema.validate(type, %{to_string(f.name) => f.default})

      refute Map.has_key?(errs, to_string(f.name)),
             "#{type}.#{f.name} default fails its own check"
    end
  end
end
