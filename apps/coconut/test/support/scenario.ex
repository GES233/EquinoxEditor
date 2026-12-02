defmodule Coconut.Scenario do
  @moduledoc "Shared workspace and patch construction helpers for tests."

  alias Coconut.Edit.{Operation, Patch, Track, Workspace}
  alias Coconut.Edit.Operations.InsertNote
  alias Coconut.Render.Channels.Lyric
  alias Coconut.Score.Note
  alias Coconut.Util.ID

  @vocal_track "vocal"

  @doc "An empty workspace with a single vocal track `\"vocal\"`."
  def base_workspace do
    {:ok, track} = Track.new(%{id: @vocal_track, module: Track.Vocal})

    {:ok, ws} =
      Workspace.new(%{
        id: ID.generate_id("WSpc_"),
        edit_version: 0,
        tracks: %{@vocal_track => track}
      })

    ws
  end

  @doc "Inserts a note into the vocal track through the full Edit.Operation path."
  def insert_note(ws, id, after_id, span, attrs) do
    req = %InsertNote{
      track_id: @vocal_track,
      note_id: id,
      after_id: after_id,
      span: span,
      attrs: attrs
    }

    :ok = Operation.validate(req, ws)
    {:ok, ops, changes} = Operation.lower(req, ws, %Operation.Config{})
    {:ok, ws} = Workspace.apply_batch(ws, @vocal_track, ws.edit_version, ops, changes)
    ws
  end

  @doc """
  Mounts a note-anchored patch, capturing the current element's canonical
  projection as the base — the mount-at-edit-time flow.
  """
  def mount_note_patch(ws, note_id, channel, payload) do
    track = Map.fetch!(ws.tracks, @vocal_track)
    element = Map.fetch!(track.elements_by_id, note_id)
    {:ok, tp} = Tamale.Patch.new(Note.to_canonical(element), payload)

    {:ok, cp} =
      Patch.new(%{
        track_id: @vocal_track,
        channel: channel,
        anchor: %Tamale.Anchor.Ordinal{refs: [note_id], at_version: track.space.version},
        tamale_patch: tp
      })

    {:ok, ws, _minted} = Workspace.attach_patch(ws, cp)
    ws
  end

  @doc "The default check channels: lyric on the vocal track."
  def default_channels, do: %{lyric: Lyric}
end
