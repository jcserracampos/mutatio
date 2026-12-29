defmodule MutatioTest do
  use ExUnit.Case, async: true

  describe "version/0" do
    test "returns the project version" do
      assert Mutatio.version() == Mix.Project.config()[:version]
    end
  end
end
