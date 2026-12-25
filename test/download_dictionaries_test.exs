defmodule Unicode.String.DownloadDictionariesTest do
  # Runs synchronously - it sets environment variables, which are global.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Mix.Tasks.Unicode.String.Download.Dictionaries

  @unsafe "UNICODE_STRING_UNSAFE_HTTPS"
  @legacy_unsafe "UNICODE_UNSAFE_HTTPS"
  @timeout "UNICODE_STRING_HTTP_TIMEOUT"

  setup do
    saved = Map.new([@unsafe, @legacy_unsafe, @timeout], &{&1, System.get_env(&1)})

    on_exit(fn ->
      for {name, value} <- saved do
        restore(name, value)
      end
    end)

    for name <- Map.keys(saved) do
      System.delete_env(name)
    end

    :ok
  end

  defp restore(name, nil) do
    System.delete_env(name)
  end

  defp restore(name, value) do
    System.put_env(name, value)
  end

  test "the dictionaries come from a pinned ICU release, not a branch" do
    assert Dictionaries.icu_release() =~ ~r/^release-\d+\.\d+$/
    assert Dictionaries.root_url() =~ "/icu/#{Dictionaries.icu_release()}/"
  end

  test "certificates are verified unless the unsafe variable is set to a true value" do
    assert Dictionaries.secure_ssl?()

    for value <- ["", "false", "FALSE", "nil", "NIL", " false "] do
      System.put_env(@unsafe, value)
      assert Dictionaries.secure_ssl?(), "verifies with #{inspect(value)}"
    end

    for value <- ["true", "TRUE", "1", "yes", "0", "no", "off"] do
      System.put_env(@unsafe, value)
      refute Dictionaries.secure_ssl?(), "does not verify with #{inspect(value)}"
    end
  end

  test "the former unsafe variable is read when the current one is unset or empty" do
    System.put_env(@legacy_unsafe, "true")
    refute Dictionaries.secure_ssl?()

    System.put_env(@unsafe, "")
    refute Dictionaries.secure_ssl?()

    System.put_env(@unsafe, "false")
    assert Dictionaries.secure_ssl?()
  end

  test "a timeout is read from the environment and must be positive milliseconds" do
    assert Dictionaries.milliseconds_from_env(@timeout, "120000") == {:ok, 120_000}

    System.put_env(@timeout, "5000")
    assert Dictionaries.milliseconds_from_env(@timeout, "120000") == {:ok, 5000}

    for value <- ["abc", "0", "-1", "10s"] do
      System.put_env(@timeout, value)

      assert Dictionaries.milliseconds_from_env(@timeout, "120000") ==
               {:error, {:invalid_milliseconds, @timeout, value}}
    end
  end

  test "get/2 returns an error for a malformed timeout rather than raising" do
    System.put_env(@timeout, "abc")

    assert Dictionaries.get("http://127.0.0.1:1/dictionary.txt") ==
             {:error, {:invalid_milliseconds, @timeout, "abc"}}
  end

  test "get/2 returns an error when the server closes the connection" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listener)

    server =
      Task.async(fn ->
        {:ok, socket} = :gen_tcp.accept(listener)
        :gen_tcp.close(socket)
      end)

    Application.ensure_all_started(:inets)

    log =
      capture_log(fn ->
        assert {:error, _reason} = Dictionaries.get("http://127.0.0.1:#{port}/dictionary.txt")
      end)

    assert log =~ "Failed to download"

    Task.await(server)
    :gen_tcp.close(listener)
  end

  describe "fetch/1" do
    @describetag :tmp_dir

    test "makes no request for a file that is already downloaded", %{tmp_dir: directory} do
      {base_url, requests} = start_server(%{"/thai.txt" => "from the server"})
      destination = Path.join(directory, "thai.txt")
      File.write!(destination, "words")

      log =
        capture_log(fn ->
          assert Dictionaries.fetch([file(base_url, destination, "words")]) == []
        end)

      assert log =~ "already downloaded"
      assert File.read!(destination) == "words"
      assert requests.() == []
    end

    test "fetches only the files that are missing", %{tmp_dir: directory} do
      {base_url, requests} = start_server(%{"/thai.txt" => "thai", "/lao.txt" => "lao"})
      thai = Path.join(directory, "thai.txt")
      lao = Path.join(directory, "lao.txt")
      File.write!(thai, "thai")

      capture_log(fn ->
        files = [file(base_url, thai, "thai"), file(base_url, lao, "lao")]
        assert Dictionaries.fetch(files) == []
      end)

      assert File.read!(lao) == "lao"
      assert requests.() == ["/lao.txt"]
      assert Enum.sort(File.ls!(directory)) == ["lao.txt", "thai.txt"]
    end

    test "replaces a truncated, empty or older file", %{tmp_dir: directory} do
      {base_url, requests} = start_server(%{"/thai.txt" => "all the words"})
      destination = Path.join(directory, "thai.txt")

      for contents <- ["all the", "", "words of an older release"] do
        File.write!(destination, contents)

        capture_log(fn ->
          assert Dictionaries.fetch([file(base_url, destination, "all the words")]) == []
        end)

        assert File.read!(destination) == "all the words"
      end

      assert length(requests.()) == 3
    end

    test "names every file it could not fetch and keeps the rest", %{tmp_dir: directory} do
      {base_url, _requests} = start_server(%{"/lao.txt" => "lao", "/khmer.txt" => "wrong"})

      [thai, lao, khmer] =
        Enum.map(["thai.txt", "lao.txt", "khmer.txt"], &Path.join(directory, &1))

      File.write!(khmer, "old")

      files = [
        file(base_url, thai, "thai"),
        file(base_url, lao, "lao"),
        file(base_url, khmer, "khmer")
      ]

      capture_log(fn ->
        assert [{thai_url, 404}, {khmer_url, {:unexpected_sha256, _actual}}] =
                 Dictionaries.fetch(files)

        assert thai_url == base_url <> "/thai.txt"
        assert khmer_url == base_url <> "/khmer.txt"
      end)

      assert File.read!(lao) == "lao"
      assert File.read!(khmer) == "old"
      refute File.exists?(thai)
    end

    test "returns a write failure and leaves no temporary file", %{tmp_dir: directory} do
      {base_url, _requests} = start_server(%{"/thai.txt" => "thai"})
      destination = Path.join(directory, "thai.txt")
      # A directory in the way of the file makes the rename fail.
      File.mkdir_p!(Path.join(destination, "occupied"))

      capture_log(fn ->
        assert [{_url, {:write, ^destination, _reason}}] =
                 Dictionaries.fetch([file(base_url, destination, "thai")])
      end)

      assert File.ls!(directory) == ["thai.txt"]
    end
  end

  test "a failed download stops the task with every failure named" do
    assert Dictionaries.report_failures([]) == :ok

    failures = [
      {"https://example.test/thaidict.txt", :econnrefused},
      {"https://example.test/cjdict.txt", 404}
    ]

    error = assert_raise Mix.Error, fn -> Dictionaries.report_failures(failures) end
    assert error.message =~ "Could not download 2 of the unicode_string dictionaries"
    assert error.message =~ "thaidict.txt: :econnrefused"
    assert error.message =~ "cjdict.txt: 404"
  end

  defp file(base_url, destination, contents) do
    hash = :crypto.hash(:sha256, contents)

    {base_url <> "/" <> Path.basename(destination), destination,
     Base.encode16(hash, case: :lower)}
  end

  # A server on the loopback interface that answers the paths in `bodies`, and
  # a function returning the paths requested of it so far, in order.
  defp start_server(bodies) do
    Application.ensure_all_started(:inets)
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)
    requested = start_supervised!({Agent, fn -> [] end})
    start_supervised!({Task, fn -> serve(listener, bodies, requested) end})

    {"http://127.0.0.1:#{port}", fn -> Enum.reverse(Agent.get(requested, & &1)) end}
  end

  defp serve(listener, bodies, requested) do
    {:ok, socket} = :gen_tcp.accept(listener)
    {:ok, request} = :gen_tcp.recv(socket, 0)
    ["GET", path | _rest] = String.split(request, " ")
    Agent.update(requested, &[path | &1])
    :ok = :gen_tcp.send(socket, response(bodies[path]))
    :gen_tcp.close(socket)
    serve(listener, bodies, requested)
  end

  defp response(nil) do
    "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
  end

  defp response(body) do
    "HTTP/1.1 200 OK\r\ncontent-length: #{byte_size(body)}\r\nconnection: close\r\n\r\n#{body}"
  end
end
