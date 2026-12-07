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
end
