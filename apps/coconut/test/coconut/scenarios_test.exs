defmodule Coconut.ScenariosTest do
  use ExUnit.Case, async: false

  alias Coconut.Edit.{Operation, Workspace}
  alias Coconut.Render.Resolve

  import Coconut.Scenario,
    only: [base_workspace: 0, insert_note: 5, mount_note_patch: 4, default_channels: 0]

  test "G-INT-01: split 后 patch 存活于左半且 resolve（右半无 patch）" do
    ws =
      base_workspace()
      |> insert_note("n1", :head, {0, 480}, %{pitch: 62})
      |> insert_note("n2", "n1", {480, 960}, %{pitch: 62})
      |> insert_note("n3", "n2", {960, 1440}, %{pitch: 62})
      |> mount_note_patch("n2", :lyric, %{lyric: "らん"})

    assert {:ok, %{passed: true, survivors: [_]}} = Resolve.run_check(ws, default_channels())

    final_ws =
      apply_edit(ws, %Coconut.Edit.Operations.SplitNote{
        track_id: "vocal",
        note_id: "n2",
        at_tick: 720,
        new_id: "n2_b"
      })

    assert {:ok, %{passed: true, survivors: survivors}} =
             Resolve.run_check(final_ws, default_channels())

    assert [%{anchor: %Tamale.Anchor.Ordinal{refs: ["n2"]}}] = survivors
    assert final_ws.tracks["vocal"].dead_patches == []
    assert "n2_b" in final_ws.tracks["vocal"].space.ids
  end

  test "G-INT-02: 内容编辑 → digest 失配 → conflict（不静默 apply）" do
    ws =
      base_workspace()
      |> insert_note("n1", :head, {0, 480}, %{pitch: 62})
      |> insert_note("n2", "n1", {480, 960}, %{pitch: 62})
      |> mount_note_patch("n2", :lyric, %{lyric: "らん"})

    assert {:ok, %{passed: true}} = Resolve.run_check(ws, default_channels())

    final_ws =
      apply_edit(ws, %Coconut.Edit.Operations.EditNote{
        track_id: "vocal",
        note_id: "n2",
        changes: %{pitch: 65}
      })

    assert {:ok, %{passed: false, entries: [%{kind: :conflict}]}} =
             Resolve.run_check(final_ws, default_channels())

    assert final_ws.tracks["vocal"].dead_patches == []
  end

  defp apply_edit(ws, op) do
    :ok = Operation.validate(op, ws)
    {:ok, ops, changes} = Operation.lower(op, ws, %Operation.Config{})
    {:ok, ws} = Workspace.apply_batch(ws, op.track_id, ws.edit_version, ops, changes)
    ws
  end
end
