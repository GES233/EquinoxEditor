defmodule Neume.DiffSingerWindowedTest do
  @moduledoc """
  分窗增量渲染测试：用按词计帧的计数假 client 验证缓存命中/失效粒度，
  不依赖真声库。
  """

  use ExUnit.Case, async: false

  alias Neume.Editor
  alias Neume.VoicebankFixture

  defmodule CountingClient do
    @behaviour NeumeOpuDs.Worker

    @frame_rate 44_100 / 512

    @impl true
    def call(%{action: "encode", notes: notes}, config) do
      count(config, "encode")
      tokens = Map.new(notes, &{to_string(&1.id), [["zh", "a"]]})
      {:ok, %{"tokens" => tokens}}
    end

    def call(%{action: "expand", words: words} = payload, config) do
      count(config, "expand")

      {:ok,
       %{"note_phonemes" => Neume.FakePhonemes.note_phonemes(words, Map.get(payload, :groups))}}
    end

    def call(%{action: "check", words: words} = payload, config) do
      count(config, "check")

      {boundaries, _cursor, _ordinal} =
        Enum.reduce(words, {[], 0, -1}, fn [phonemes, seconds | _rest], {acc, cursor, ordinal} ->
          frames = round(seconds * @frame_rate)
          rest? = Enum.all?(phonemes, fn [_lang, phone] -> phone == "SP" end)
          ordinal = if rest?, do: ordinal, else: ordinal + 1

          boundary = %{
            "language" => "zh",
            "symbol" => if(rest?, do: "SP", else: "a"),
            "type" => if(rest?, do: "rest", else: "vowel"),
            "start_frame" => cursor,
            "end_frame" => cursor + frames,
            "note_index" => if(rest?, do: nil, else: ordinal),
            "phoneme_index" => 0
          }

          {[boundary | acc], cursor + frames, ordinal}
        end)

      durations =
        Enum.flat_map(words, fn [phonemes, seconds | _rest] ->
          List.duplicate(round(seconds * @frame_rate), max(length(phonemes), 1))
        end)

      frame_count = Enum.sum(durations)

      {:ok,
       %{
         "ph_dur" => durations,
         "pitch_pred_midi" => List.duplicate(60.0, frame_count),
         "total_frames" => frame_count,
         "lead_in_sec" => 0.5,
         "note_phonemes" => Neume.FakePhonemes.note_phonemes(words, Map.get(payload, :groups)),
         "phonemes" => Enum.reverse(boundaries)
       }}
    end

    def call(%{action: "render", out_path: path, ph_dur: ph_dur}, config) do
      count(config, "render")
      frames = Enum.sum(ph_dur)
      samples = frames * 512
      :ok = Neume.Wav.write(path, :binary.copy(<<0, 0>>, samples), 44_100)

      {:ok,
       %{
         "path" => path,
         "sample_rate" => 44_100,
         "frames" => frames,
         "samples" => samples,
         "duration_sec" => samples / 44_100
       }}
    end

    defp count(config, action) do
      case Map.get(config, :test_pid) do
        nil -> :ok
        pid -> send(pid, {:worker_call, action})
      end
    end
  end

  defmodule CancellingClient do
    @moduledoc """
    委托 CountingClient，在首个 render 调用时取消随 config 传入的令牌：
    在途窗口跑完（协作不抢占），后续窗口在乐句边界轮询到取消后终止。
    """
    @behaviour NeumeOpuDs.Worker

    @impl true
    def call(%{action: "render"} = payload, config) do
      if token = Map.get(config, :cancel_token) do
        Oi.CancelToken.cancel(token)
      end

      CountingClient.call(payload, config)
    end

    def call(payload, config), do: CountingClient.call(payload, config)
  end

  @tag tmp_dir: true
  test "分窗缓存：编辑只失效内容变化的窗口", %{tmp_dir: tmp_dir} do
    voicebank = VoicebankFixture.diffsinger(tmp_dir)

    assert {:ok, editor} =
             Editor.new(
               voicebank_path: voicebank,
               voicebank_mode: :stock,
               diffsinger_client: CountingClient,
               diffsinger_client_config: %{test_pid: self()},
               output_dir: Path.join(tmp_dir, "renders")
             )

    # 窗 A：n1+n2（gap 0）；空档 3840 tick = 8 拍 >= 3 拍 → 切开
    # 窗 B：n3
    assert {:ok, editor} =
             Editor.insert_note(editor, "n1", :head, {0, 480}, %{pitch: 60, lyric: "啊"})

    assert {:ok, editor} =
             Editor.insert_note(editor, "n2", "n1", {480, 960}, %{pitch: 62, lyric: "吧"})

    assert {:ok, editor} =
             Editor.insert_note(editor, "n3", "n2", {4800, 5280}, %{pitch: 64, lyric: "灿"})

    assert {:ok, editor, artifact} = Editor.render(editor)

    assert [
             %{note_ids: ["n1", "n2"], cache: :miss, start_tick: 0, end_tick: 1440},
             %{note_ids: ["n3"], cache: :miss, start_tick: 3840, end_tick: 5280}
           ] = artifact.windows

    calls = drain_worker_calls()
    assert Enum.count(calls, &(&1 == "render")) == 2
    assert Enum.count(calls, &(&1 == "check")) == 2

    # n3 起点 5.0s（4800 tick / 960），全局帧约定 = (5.0 + lead_in 0.5) * 帧率
    vowel3 = Enum.find(artifact.phonemes, &(&1.note_id == "n3"))
    assert_in_delta vowel3.start_frame, 5.5 * 44_100 / 512, 1

    # 无编辑再渲染：全部命中，无 worker 调用
    assert {:ok, editor, artifact2} = Editor.render(editor)
    assert Enum.all?(artifact2.windows, &(&1.cache == :hit))
    assert drain_calls("render") == []
    assert artifact2.phonemes == artifact.phonemes

    # 编辑 n1（窗 A）：仅窗 A 失效
    assert {:ok, editor} = Editor.edit_note(editor, "n1", %{lyric: "呣"})
    assert {:ok, editor, artifact3} = Editor.render(editor)
    assert [%{cache: :miss}, %{cache: :hit}] = artifact3.windows
    assert Enum.count(drain_calls("render")) == 1

    # 给 n3（窗 B）挂 pitch pin：仅窗 B 失效
    assert {:ok, editor} = Editor.mount_pitch(editor, "n3", [[4900, 66]])
    assert {:ok, _editor, artifact4} = Editor.render(editor)
    assert [%{cache: :hit}, %{cache: :miss}] = artifact4.windows
    assert Enum.count(drain_calls("render")) == 1
  end

  @tag tmp_dir: true
  test "公开 legacy render/5 命中窗口缓存时不调用 worker", %{tmp_dir: tmp_dir} do
    voicebank = VoicebankFixture.diffsinger(tmp_dir)

    assert {:ok, editor} =
             Editor.new(
               voicebank_path: voicebank,
               voicebank_mode: :stock,
               diffsinger_client: CountingClient,
               diffsinger_client_config: %{test_pid: self()},
               output_dir: Path.join(tmp_dir, "renders")
             )

    assert {:ok, editor} =
             Editor.insert_note(editor, "n1", :head, {0, 480}, %{pitch: 60, lyric: "啊"})

    assert {:ok, editor} =
             Editor.insert_note(editor, "n2", "n1", {4800, 5280}, %{pitch: 64, lyric: "米"})

    {:ok, request} = Coconut.request(editor.session)
    pins = %{pitch: %{}, duration: %{}}
    args = [editor.pipeline_state, request.snapshot, pins, request.globals, editor.track_id]

    assert {:ok, first} = apply(NeumeOpuDs.Pipeline, :render, args)
    assert Enum.all?(first.windows, &(&1.cache == :miss))
    assert Enum.count(drain_calls("render")) == 2
    assert {:ok, first_bytes} = File.read(first.path)

    assert {:ok, second} = apply(NeumeOpuDs.Pipeline, :render, args)
    assert Enum.all?(second.windows, &(&1.cache == :hit))
    assert drain_worker_calls() == []
    assert second.phonemes == first.phonemes
    assert {:ok, ^first_bytes} = File.read(second.path)
  end

  @tag tmp_dir: true
  test "analyze 走 Analysis-only 图，不触发 render 也不写音频", %{tmp_dir: tmp_dir} do
    voicebank = VoicebankFixture.diffsinger(tmp_dir)

    assert {:ok, editor} =
             Editor.new(
               voicebank_path: voicebank,
               voicebank_mode: :stock,
               diffsinger_client: CountingClient,
               diffsinger_client_config: %{test_pid: self()},
               output_dir: Path.join(tmp_dir, "renders")
             )

    assert {:ok, editor} =
             Editor.insert_note(editor, "n1", :head, {0, 480}, %{pitch: 60, lyric: "啊"})

    assert {:ok, editor} =
             Editor.insert_note(editor, "n2", "n1", {4800, 5280}, %{pitch: 64, lyric: "米"})

    assert {:ok, _editor, analysis} = Editor.analyze(editor)
    assert analysis.frame_rate == 44_100 / 512
    assert analysis.total_frames > 0
    assert Enum.map(analysis.notes, & &1.id) == ["n1", "n2"]

    assert [
             %{id: {"vocal", 0}, note_ids: ["n1"], start_tick: 0, end_tick: 960},
             %{id: {"vocal", 3840}, note_ids: ["n2"], start_tick: 3840, end_tick: 5280}
           ] = analysis.phrases

    assert Enum.any?(analysis.phonemes, &(&1.note_id == "n2" and &1.type == "vowel"))

    # 只跑了 encode + check，没有 render；不产出任何 WAV
    assert drain_calls("render") == []
    assert Path.wildcard(Path.join(tmp_dir, "renders/**/*.wav")) == []
  end

  @tag tmp_dir: true
  test "check 通过时返回 analysis 报告", %{tmp_dir: tmp_dir} do
    voicebank = VoicebankFixture.diffsinger(tmp_dir)

    assert {:ok, editor} =
             Editor.new(
               voicebank_path: voicebank,
               voicebank_mode: :stock,
               diffsinger_client: CountingClient,
               diffsinger_client_config: %{test_pid: self()},
               output_dir: Path.join(tmp_dir, "renders")
             )

    assert {:ok, editor} =
             Editor.insert_note(editor, "n1", :head, {0, 480}, %{pitch: 60, lyric: "啊"})

    assert {:ok, _editor, %{analysis: analysis}} = Editor.check(editor)
    assert analysis.total_frames > 0
  end

  @tag tmp_dir: true
  test "check 会继续检查后续乐句并聚合带定位的模型错误", %{tmp_dir: tmp_dir} do
    defmodule SelectiveClient do
      @behaviour NeumeOpuDs.Worker
      def call(%{action: "encode", notes: [%{id: id}]}, _config),
        do: {:ok, %{"tokens" => %{id => [["zh", "a"]]}}}

      def call(%{action: "check", words: words} = payload, config) do
        send(config.test_pid, {:checked_phrase, length(words)})
        symbols = Enum.flat_map(words, &hd/1)

        if Enum.any?(symbols, fn [_language, symbol] -> symbol == "bad" end) do
          {:error, :rejected_phrase}
        else
          CountingClient.call(payload, config)
        end
      end

      def call(payload, config), do: CountingClient.call(payload, config)
    end

    voicebank = VoicebankFixture.diffsinger(tmp_dir)

    assert {:ok, editor} =
             Editor.new(
               voicebank_path: voicebank,
               voicebank_mode: :stock,
               diffsinger_client: SelectiveClient,
               diffsinger_client_config: %{test_pid: self()},
               output_dir: Path.join(tmp_dir, "renders")
             )

    assert {:ok, editor} =
             Editor.insert_note(editor, "bad", :head, {0, 480}, %{
               pitch: 60,
               lyric: "坏",
               phonemes: [["zh", "bad"]]
             })

    assert {:ok, editor} =
             Editor.insert_note(editor, "good", "bad", {4800, 5280}, %{
               pitch: 64,
               lyric: "好",
               phonemes: [["zh", "good"]]
             })

    assert {:error,
            {:check_failed,
             [
               %{
                 kind: :model,
                 track_id: "vocal",
                 phrase_id: {"vocal", 0},
                 span: {0, 960},
                 note_ids: ["bad"],
                 reason: reason
               }
             ]}} = Editor.check(editor)

    assert inspect(reason) =~ "rejected_phrase"
    assert length(drain_checked_phrases()) == 2
  end

  @tag tmp_dir: true
  test "tempo 编辑使所有窗口缓存失效（render_key 含 tempo_map）", %{tmp_dir: tmp_dir} do
    voicebank = VoicebankFixture.diffsinger(tmp_dir)

    assert {:ok, editor} =
             Editor.new(
               voicebank_path: voicebank,
               voicebank_mode: :stock,
               diffsinger_client: CountingClient,
               diffsinger_client_config: %{test_pid: self()},
               output_dir: Path.join(tmp_dir, "renders")
             )

    assert {:ok, editor} =
             Editor.insert_note(editor, "n1", :head, {0, 480}, %{pitch: 60, lyric: "啊"})

    assert {:ok, editor} =
             Editor.insert_note(editor, "n2", "n1", {4800, 5280}, %{pitch: 62, lyric: "吧"})

    assert {:ok, editor, artifact} = Editor.render(editor)
    assert Enum.all?(artifact.windows, &(&1.cache == :miss))

    # 排空首次渲染的 worker 调用，后续断言才有意义。
    _ = drain_worker_calls()

    # 无编辑再渲染：全部命中
    assert {:ok, editor, artifact2} = Editor.render(editor)
    assert Enum.all?(artifact2.windows, &(&1.cache == :hit))
    assert drain_calls("render") == []

    # tempo 台阶属于全局轨，手势在 MultiTrack/facade 层（本测试直达 session
    # 只为验证 render_key 对 tempo_map 的敏感性）：插入后所有窗口 miss。
    {:ok, session} =
      Coconut.edit(editor.session, %Coconut.Edit.Operations.InsertNote{
        track_id: "global:tempo",
        note_id: "t0",
        after_id: :head,
        span: {0, 1},
        attrs: %{bpm: 60}
      })

    editor = %{editor | session: session}

    assert {:ok, _editor, artifact3} = Editor.render(editor)
    assert length(artifact3.windows) == 2
    assert Enum.all?(artifact3.windows, &(&1.cache == :miss))
    assert Enum.count(drain_calls("render")) == 2
  end

  @tag tmp_dir: true
  test "协作取消：在途窗口跑完，后续窗口在乐句边界终止", %{tmp_dir: tmp_dir} do
    voicebank = VoicebankFixture.diffsinger(tmp_dir)
    token = Oi.CancelToken.new()

    assert {:ok, editor} =
             Editor.new(
               voicebank_path: voicebank,
               voicebank_mode: :stock,
               diffsinger_client: CancellingClient,
               diffsinger_client_config: %{test_pid: self(), cancel_token: token},
               output_dir: Path.join(tmp_dir, "renders")
             )

    # 两个窗口：n1 一窗，空档 >= 3 拍切开，n2 一窗。
    assert {:ok, editor} =
             Editor.insert_note(editor, "n1", :head, {0, 480}, %{pitch: 60, lyric: "啊"})

    assert {:ok, editor} =
             Editor.insert_note(editor, "n2", "n1", {4800, 5280}, %{pitch: 64, lyric: "灿"})

    # 窗 1 render 调用期间令牌被取消：窗 1 跑完，窗 2 在乐句边界终止。
    assert {:error, :render_cancelled} = Editor.render(editor, cancel_token: token)
    assert Enum.count(drain_calls("render")) == 1

    # 取消不污染缓存与 editor：不带令牌重渲，窗 1 命中、窗 2 补渲。
    assert {:ok, _editor, artifact} = Editor.render(editor)
    assert [%{cache: :hit}, %{cache: :miss}] = artifact.windows
    assert Enum.count(drain_calls("render")) == 1
  end

  @tag tmp_dir: true
  test "进度回调：逐乐句上报 index/count 与缓存命中", %{tmp_dir: tmp_dir} do
    voicebank = VoicebankFixture.diffsinger(tmp_dir)

    assert {:ok, editor} =
             Editor.new(
               voicebank_path: voicebank,
               voicebank_mode: :stock,
               diffsinger_client: CountingClient,
               diffsinger_client_config: %{test_pid: self()},
               output_dir: Path.join(tmp_dir, "renders")
             )

    # 两个窗口：n1 一窗，空档 >= 3 拍切开，n2 一窗。
    assert {:ok, editor} =
             Editor.insert_note(editor, "n1", :head, {0, 480}, %{pitch: 60, lyric: "啊"})

    assert {:ok, editor} =
             Editor.insert_note(editor, "n2", "n1", {4800, 5280}, %{pitch: 64, lyric: "灿"})

    test_pid = self()
    progress = fn payload -> send(test_pid, {:progress, payload}) end

    assert {:ok, editor, _artifact} = Editor.render(editor, progress: progress)

    assert_received {:progress,
                     %{kind: :phrase, track_id: "vocal", index: 1, count: 2, cache: :miss}}

    assert_received {:progress,
                     %{kind: :phrase, track_id: "vocal", index: 2, count: 2, cache: :miss}}

    # 重渲全部命中缓存，进度照常上报（cache: :hit）。
    assert {:ok, _editor, _artifact} = Editor.render(editor, progress: progress)

    assert_received {:progress, %{kind: :phrase, index: 1, count: 2, cache: :hit}}
    assert_received {:progress, %{kind: :phrase, index: 2, count: 2, cache: :hit}}
  end

  defp drain_checked_phrases do
    receive do
      {:checked_phrase, count} -> [count | drain_checked_phrases()]
    after
      0 -> []
    end
  end

  defp drain_worker_calls do
    receive do
      {:worker_call, action} -> [action | drain_worker_calls()]
    after
      0 -> []
    end
  end

  defp drain_calls(action) do
    receive do
      {:worker_call, ^action} -> [action | drain_calls(action)]
      {:worker_call, _other} -> drain_calls(action)
    after
      0 -> []
    end
  end
end
