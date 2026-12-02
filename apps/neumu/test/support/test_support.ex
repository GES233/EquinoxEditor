defmodule Neumu.TestSupport do
  @moduledoc false

  import ExUnit.Assertions
  import ExUnit.Callbacks, only: [on_exit: 1]

  alias Neumu.ProjectStub

  def fixture_project(tmp_dir, opts \\ []) do
    {registry, stock} = ProjectStub.stock_registry(tmp_dir)
    project_id = "project-#{System.unique_integer([:positive])}"
    client = Keyword.get(opts, :client, ProjectStub.UnusedClient)

    {:ok, _pid} =
      Neumu.create_project(project_id, ProjectStub.open_opts(registry, tmp_dir, client))

    close_on_exit(project_id)

    tracks = Keyword.get(opts, :tracks, [])

    tracks
    |> Enum.with_index(1)
    |> Enum.each(fn {track_id, history_pin} ->
      {:ok, ^history_pin} = Neumu.add_track(project_id, track_id, stock.id)
    end)

    if Keyword.get(opts, :with_note, false) do
      history_pin = length(tracks) + 1

      {:ok, ^history_pin} =
        Neumu.insert_note(project_id, "lead", "n1", :head, {0, 480}, %{
          pitch: 60,
          lyric: "la",
          phonemes: [["zh", "l"], ["zh", "a"]]
        })
    end

    %{project_id: project_id, registry: registry, stock: stock}
  end

  def close_on_exit(project_id) do
    on_exit(fn ->
      if Neumu.ProjectServer.whereis(project_id), do: Neumu.close_project(project_id)
    end)
  end

  def snapshot!(project_id) do
    {:ok, snapshot} = Neumu.snapshot(project_id)
    snapshot
  end

  def track(snapshot, track_id), do: Enum.find(snapshot.tracks, &(&1.id == track_id))

  def notes(snapshot, track_id \\ "lead"),
    do: snapshot |> track(track_id) |> Map.fetch!(:notes)

  def notes!(project_id, track_id \\ "lead"),
    do: project_id |> snapshot!() |> notes(track_id)

  def pins!(project_id, track_id \\ "lead"),
    do: project_id |> snapshot!() |> track(track_id) |> Map.fetch!(:pins)

  # 阻塞式 renderer：报告自身 pid 并等待测试进程放行。
  def blocking_renderer(test_pid) do
    fn _multi_track ->
      send(test_pid, {:render_started, self()})

      receive do
        :release_render -> {:ok, ProjectStub.mix_artifact()}
      end
    end
  end

  # 递归断言投影/令牌只含 plain data：无 PID/函数/引用/端口，无遗留 struct。
  def assert_plain_data(term) do
    refute is_pid(term) or is_function(term) or is_reference(term) or is_port(term),
           "泄露运行时对象：#{inspect(term)}"

    cond do
      is_struct(term) -> flunk("泄露 struct：#{inspect(term)}")
      is_map(term) -> Enum.each(term, fn {k, v} -> assert_plain_data({k, v}) end)
      is_tuple(term) -> term |> Tuple.to_list() |> Enum.each(&assert_plain_data/1)
      is_list(term) -> Enum.each(term, &assert_plain_data/1)
      true -> :ok
    end
  end

  # 递归断言结构化投影字段不含 tuple（`:reason` 键例外：facade 契约保持
  # 结构化 tagged term，末端转换归壳层——见 docs/facade-protocol.md）。
  def refute_projection_tuples(term, path \\ [])

  def refute_projection_tuples(%{reason: _} = map, path) when is_map(map) do
    Enum.each(map, fn
      {:reason, _reason} -> :ok
      {key, value} -> refute_projection_tuples(value, path ++ [key])
    end)
  end

  def refute_projection_tuples(map, path) when is_map(map) do
    Enum.each(map, fn {key, value} -> refute_projection_tuples(value, path ++ [key]) end)
  end

  def refute_projection_tuples(tuple, path) when is_tuple(tuple),
    do: flunk("tuple 泄露于 #{inspect(path)}：#{inspect(tuple)}")

  def refute_projection_tuples(list, path) when is_list(list) do
    list
    |> Enum.with_index()
    |> Enum.each(fn {value, index} -> refute_projection_tuples(value, path ++ [index]) end)
  end

  def refute_projection_tuples(_term, _path), do: :ok
end
