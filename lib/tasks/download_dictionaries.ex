defmodule Mix.Tasks.Unicode.String.Download.Dictionaries do
  use Mix.Task
  require Logger

  # The ICU release the dictionaries are fetched from. Pinned so that every
  # download gives the same files; the dictionaries last changed in ICU 74.
  @icu_release "release-79.1"

  @root_url "https://raw.githubusercontent.com/unicode-org/icu/#{@icu_release}/icu4c/source/data/brkitr/dictionaries"

  # Each file in the ICU repository, the name it is kept under and its SHA-256
  # at `@icu_release`. A file on disk with this hash is not fetched again, so
  # the hashes must be updated whenever the release is.
  @dictionaries [
    {"thaidict.txt", "thai.txt",
     "3166abde40c0f44ab91c28f5ce96d7d1472cb7882e1c0bda0a72f8f69dba4274"},
    {"laodict.txt", "lao.txt",
     "3c876934a3fa81031d2333525eafaca6a7c9f842e3b98f18c38880420afb5d36"},
    {"khmerdict.txt", "khmer.txt",
     "87bee2d17cd5148aa36957eb05409eefc124de8ad519b81b789298ef3e60b5d9"},
    {"cjdict.txt", "chinese_japanese.txt",
     "e73fd72048981d0cc13e9dc436a7eaba07ffb6eff58c8a59dc75c1df746663a0"},
    {"burmesedict.txt", "burmese.txt",
     "61d8abc3d9102b2f9bf0c9f44db0d7ab89b18172d8cd26832e4c83174bd8673b"}
  ]

  @unicode_unsafe_https "UNICODE_STRING_UNSAFE_HTTPS"
  @legacy_unicode_unsafe_https "UNICODE_UNSAFE_HTTPS"
  @unicode_http_timeout "UNICODE_STRING_HTTP_TIMEOUT"
  @unicode_http_connection_timeout "UNICODE_STRING_HTTP_CONNECTION_TIMEOUT"
  @unicode_default_timeout "120000"
  @unicode_default_connection_timeout "60000"

  @app_name :unicode_string

  @static_certificate_locations [
    # Debian/Ubuntu/Gentoo etc.
    "/etc/ssl/certs/ca-certificates.crt",

    # Fedora/RHEL 6
    "/etc/pki/tls/certs/ca-bundle.crt",

    # OpenSUSE
    "/etc/ssl/ca-bundle.pem",

    # OpenELEC
    "/etc/pki/tls/cacert.pem",

    # CentOS/RHEL 7
    "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",

    # Open SSL on MacOS
    "/usr/local/etc/openssl/cert.pem",

    # MacOS & Alpine Linux
    "/etc/ssl/cert.pem"
  ]

  @moduledoc """
  Downloads the dictionaries used for word breaking in Chinese, Japanese,
  Thai, Lao, Khmer and Burmese, and for line breaking in Thai, Lao, Khmer and
  Burmese.

  The dictionaries are not part of the Hex package. This task fetches the five
  files from the ICU repository at the pinned release #{inspect(@icu_release)} and
  writes them to the `priv/dictionaries` directory of `unicode_string`, which in
  a project that depends on it is `deps/unicode_string/priv/dictionaries`.

      mix unicode.string.download.dictionaries

  A file that is already there and is the one in the pinned release, checked by
  its SHA-256 hash, is not fetched again. When all five are there the task makes
  no network request. A file that is missing, incomplete, altered or from
  another release is fetched. To fetch a file afresh, delete it first.

  The task exits with a non-zero status, naming each file, if any download or
  write fails, or if what was downloaded does not have the expected hash, so a
  CI or Docker build step stops rather than carrying on without the
  dictionaries. Files that were downloaded are kept.

  ### Environment variables

  * `UNICODE_STRING_HTTP_TIMEOUT` is the number of milliseconds a download may
    take. The default is #{@unicode_default_timeout}.

  * `UNICODE_STRING_HTTP_CONNECTION_TIMEOUT` is the number of milliseconds
    allowed to connect. The default is #{@unicode_default_connection_timeout}.

  * `UNICODE_STRING_UNSAFE_HTTPS`, when set to anything other than an empty
    string, `false` or `nil` in any case, turns off certificate verification.
    `UNICODE_UNSAFE_HTTPS` is read when it is not set or is empty.

  * `HTTPS_PROXY` or `https_proxy` is the proxy to download through.

  The [Dictionaries](dictionaries.md) guide says when the dictionaries are
  needed and how to keep them in a release, CI or Docker build.

  """

  @shortdoc "Download the Unicode word and line break dictionaries"

  @doc false
  def run(_arguments) do
    check_timeouts()
    Application.ensure_all_started(:inets)
    Application.ensure_all_started(:ssl)

    required_files()
    |> fetch()
    |> report_failures()
  end

  # Fetches each `{url, destination, sha256}` whose destination does not
  # already hold the expected contents, and returns the failures.
  @doc false
  def fetch(files) do
    files
    |> Enum.map(&fetch_file/1)
    |> Enum.flat_map(&failure/1)
  end

  defp fetch_file({_url, destination, sha256} = file) do
    if present?(destination, sha256) do
      Logger.info("#{inspect(destination)} is already downloaded")
      {:ok, destination}
    else
      download_file(file)
    end
  end

  defp present?(destination, sha256) do
    case File.read(destination) do
      {:ok, contents} -> sha256(contents) == sha256
      {:error, _reason} -> false
    end
  end

  defp sha256(contents) do
    :sha256
    |> :crypto.hash(contents)
    |> Base.encode16(case: :lower)
  end

  defp failure({:ok, _destination}) do
    []
  end

  defp failure({:error, url, reason}) do
    [{url, reason}]
  end

  @doc false
  def report_failures([]) do
    :ok
  end

  def report_failures([_ | _] = failures) do
    lines = Enum.map_join(failures, "\n", fn {url, reason} -> "  #{url}: #{inspect(reason)}" end)

    Mix.raise("""
    Could not download #{length(failures)} of the unicode_string dictionaries:

    #{lines}

    Word and line breaking in the scripts they cover fall back to the Unicode
    rules until the task succeeds.
    """)
  end

  defp required_files do
    for {source, file_name, sha256} <- @dictionaries do
      {Path.join(root_url(), source), data_path(file_name), sha256}
    end
  end

  @doc false
  def root_url do
    @root_url
  end

  @doc false
  def icu_release do
    @icu_release
  end

  defp download_file({url, destination, sha256}) do
    with {:ok, body} <- download(url),
         :ok <- verify(url, body, sha256),
         :ok <- write(url, destination, body) do
      Logger.info("Downloaded #{inspect(url)} to #{inspect(destination)}")
      {:ok, destination}
    end
  end

  defp download(url) do
    case get(url) do
      {:ok, body} -> {:ok, body}
      {:not_modified, _headers} -> {:error, url, :not_modified}
      {:error, reason} -> {:error, url, reason}
    end
  end

  defp verify(url, body, expected) do
    actual = sha256(body)

    if actual == expected do
      :ok
    else
      {:error, url, {:unexpected_sha256, actual}}
    end
  end

  # Written beside the destination and renamed over it, so an interrupted
  # write never leaves part of a dictionary under its name. The process id
  # keeps two runs at once from sharing a temporary file.
  defp write(url, destination, body) do
    temporary = "#{Path.rootname(destination)}.#{System.pid()}.txt"

    case write_and_rename(temporary, destination, body) do
      :ok ->
        :ok

      {:error, reason} ->
        File.rm(temporary)
        {:error, url, {:write, destination, reason}}
    end
  end

  defp write_and_rename(temporary, destination, body) do
    with :ok <- File.write(temporary, body) do
      File.rename(temporary, destination)
    end
  end

  @doc """
  Securely download https content from
  a URL.

  This function uses the built-in `:httpc`
  client but enables certificate verification
  which is not enabled by `:httpc` by default.

  See also https://erlef.github.io/security-wg/secure_coding_and_deployment_hardening/ssl

  ### Arguments

  * `url` is a binary URL or a `{url, list_of_headers}` tuple. If
    provided the headers are a list of `{'header_name', 'header_value'}`
    tuples. Note that the name and value are both charlists, not
    strings.

  * `options` is a keyword list of options.

  ### Options

  * `:verify_peer` is a boolean value indicating
    if peer verification should be done for this request.
    The default is `true` in which case the default
    `:ssl` options follow the [erlef guidelines](https://erlef.github.io/security-wg/secure_coding_and_deployment_hardening/ssl)
    noted above.

  * `:timeout` is the number of milliseconds available
    for the request to complete. The default is
    #{inspect(@unicode_default_timeout)}. This option may also be
    set with the `UNICODE_STRING_HTTP_TIMEOUT` environment variable.

  * `:connection_timeout` is the number of milliseconds
    available for a connection to be established to
    the remote host. The default is #{inspect(@unicode_default_connection_timeout)}.
    This option may also be set with the
    `UNICODE_STRING_HTTP_CONNECTION_TIMEOUT` environment variable.

  ### Returns

  * `{:ok, body}` if the return is successful.

  * `{:not_modified, headers}` if the request would result in
    returning the same results as one matching an etag.

  * `{:error, error}` if the download is
     unsuccessful. An error will also be logged
     in these cases.

  ### Unsafe HTTPS

  If the environment variable `UNICODE_STRING_UNSAFE_HTTPS` is
  set to anything other than an empty string, `FALSE`, `false`,
  `nil` or `NIL` then no peer verification of certificates
  is performed. `UNICODE_UNSAFE_HTTPS` is read when it is not
  set or is empty. Setting either is not recommended but may be required
  where peer verification fails for unidentified reasons.
  Please [open an issue](https://github.com/elixir-unicode/unicode_string/issues)
  if this occurs.

  ### Certificate stores

  In order to keep dependencies to a minimum,
  `get/1` attempts to locate an already installed
  certificate store. It will try to locate a
  store in the following order which is intended
  to satisfy most host systems. The certificate
  store is expected to be a path name on the
  host system.

  ```elixir
  # A certificate store configured by the
  # developer
  Application.get_env(:unicode_string, :cacertfile)

  # Populated if hex package `CAStore` is configured
  CAStore.file_path()

  # Populated if hex package `certfi` is configured
  :certifi.cacertfile()

  # Debian/Ubuntu/Gentoo etc.
  "/etc/ssl/certs/ca-certificates.crt",

  # Fedora/RHEL 6
  "/etc/pki/tls/certs/ca-bundle.crt",

  # OpenSUSE
  "/etc/ssl/ca-bundle.pem",

  # OpenELEC
  "/etc/pki/tls/cacert.pem",

  # CentOS/RHEL 7
  "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",

  # Open SSL on MacOS
  "/usr/local/etc/openssl/cert.pem",

  # MacOS & Alpine Linux
  "/etc/ssl/cert.pem"
  ```

  """
  @spec get(String.t() | {String.t(), list()}, options :: Keyword.t()) ::
          {:ok, binary} | {:not_modified, any()} | {:error, any}

  def get(url, options \\ [])

  def get(url, options) when is_binary(url) and is_list(options) do
    case get_with_headers(url, options) do
      {:ok, _headers, body} -> {:ok, body}
      other -> other
    end
  end

  def get({url, headers}, options)
      when is_binary(url) and is_list(headers) and is_list(options) do
    case get_with_headers({url, headers}, options) do
      {:ok, _headers, body} -> {:ok, body}
      other -> other
    end
  end

  @doc """
  Securely download https content from
  a URL.

  This function uses the built-in `:httpc`
  client but enables certificate verification
  which is not enabled by `:httpc` by default.

  See also https://erlef.github.io/security-wg/secure_coding_and_deployment_hardening/ssl

  ### Arguments

  * `url` is a binary URL or a `{url, list_of_headers}` tuple. If
    provided the headers are a list of `{'header_name', 'header_value'}`
    tuples. Note that the name and value are both charlists, not
    strings.

  * `options` is a keyword list of options.

  ### Options

  * `:verify_peer` is a boolean value indicating
    if peer verification should be done for this request.
    The default is `true` in which case the default
    `:ssl` options follow the [erlef guidelines](https://erlef.github.io/security-wg/secure_coding_and_deployment_hardening/ssl)
    noted above.

  * `:timeout` is the number of milliseconds available
    for the request to complete. The default is
    #{inspect(@unicode_default_timeout)}. This option may also be
    set with the `UNICODE_STRING_HTTP_TIMEOUT` environment variable.

  * `:connection_timeout` is the number of milliseconds
    available for a connection to be established to
    the remote host. The default is #{inspect(@unicode_default_connection_timeout)}.
    This option may also be set with the
    `UNICODE_STRING_HTTP_CONNECTION_TIMEOUT` environment variable.

  * `:https_proxy` is the URL of an https proxy to be used. The
    default is `nil`.

  ### Returns

  * `{:ok, body, headers}` if the return is successful.

  * `{:not_modified, headers}` if the request would result in
    returning the same results as one matching an etag.

  * `{:error, error}` if the download is
     unsuccessful. An error will also be logged
     in these cases.

  ### Unsafe HTTPS

  If the environment variable `UNICODE_STRING_UNSAFE_HTTPS` is
  set to anything other than an empty string, `FALSE`, `false`,
  `nil` or `NIL` then no peer verification of certificates
  is performed. `UNICODE_UNSAFE_HTTPS` is read when it is not
  set or is empty. Setting either is not recommended but may be required
  where peer verification fails for unidentified reasons.
  Please [open an issue](https://github.com/elixir-unicode/unicode_string/issues)
  if this occurs.

  ### Https Proxy

  A proxy URL will be looked for in the following
  locations in the order presented:

  * `options[:https_proxy]`.

  * `config :unicode_string, https_proxy: url`.

  * `config :unicode, https_proxy: url`, read for
    compatibility.

  * The environment variable `HTTPS_PROXY`.

  * The environment variable `https_proxy`.

  ### Certificate stores

  In order to keep dependencies to a minimum,
  `get/1` attempts to locate an already installed
  certificate store. It will try to locate a
  store in the following order which is intended
  to satisfy most host systems. The certificate
  store is expected to be a path name on the
  host system.

  ```elixir
  # A certificate store configured by the
  # developer
  Application.get_env(:unicode_string, :cacertfile)

  # Populated if hex package `CAStore` is configured
  CAStore.file_path()

  # Populated if hex package `certfi` is configured
  :certifi.cacertfile()

  # Debian/Ubuntu/Gentoo etc.
  "/etc/ssl/certs/ca-certificates.crt",

  # Fedora/RHEL 6
  "/etc/pki/tls/certs/ca-bundle.crt",

  # OpenSUSE
  "/etc/ssl/ca-bundle.pem",

  # OpenELEC
  "/etc/pki/tls/cacert.pem",

  # CentOS/RHEL 7
  "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",

  # Open SSL on MacOS
  "/usr/local/etc/openssl/cert.pem",

  # MacOS & Alpine Linux
  "/etc/ssl/cert.pem"
  ```

  """
  @spec get_with_headers(String.t() | {String.t(), list()}, options :: Keyword.t()) ::
          {:ok, list(), binary} | {:not_modified, any()} | {:error, any}

  def get_with_headers(request, options \\ [])

  def get_with_headers(url, options) when is_binary(url) do
    get_with_headers({url, []}, options)
  end

  def get_with_headers({url, headers}, options)
      when is_binary(url) and is_list(headers) and is_list(options) do
    hostname = String.to_charlist(URI.parse(url).host)

    case http_opts(hostname, options) do
      {:ok, http_options} -> request(String.to_charlist(url), headers, http_options, options)
      {:error, _reason} = error -> error
    end
  end

  # Dispatches on the full range of `:httpc` success and failure shapes;
  # the branch count reflects the HTTP result space, not incidental nesting.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp request(url, headers, http_options, options) do
    require Logger

    https_proxy = https_proxy(options)

    if https_proxy do
      case URI.parse(https_proxy) do
        %{host: host, port: port} when is_binary(host) and is_integer(port) ->
          :httpc.set_options([{:https_proxy, {{String.to_charlist(host), port}, []}}])

        _other ->
          Logger.bare_log(
            :warning,
            "https_proxy was set to an invalid value. Found #{inspect(https_proxy)}."
          )
      end
    end

    case :httpc.request(:get, {url, headers}, http_options, []) do
      {:ok, {{_version, 200, _}, headers, body}} ->
        {:ok, headers, body}

      {:ok, {{_version, 304, _}, headers, _body}} ->
        {:not_modified, headers}

      {_, {{_version, code, message}, _headers, _body}} ->
        Logger.bare_log(
          :error,
          "Failed to download #{inspect(url)}. " <>
            "HTTP Error: (#{code}) #{inspect(message)}"
        )

        {:error, code}

      {:error, {:failed_connect, [{_, {host, _port}}, {_, _, sys_message}]}} ->
        if sys_message == :timeout do
          Logger.bare_log(
            :error,
            "Timeout connecting to #{inspect(host)} to download #{inspect(url)}. " <>
              "Connection time exceeded #{http_options[:connect_timeout]}ms."
          )

          {:error, :connection_timeout}
        else
          Logger.bare_log(
            :error,
            "Failed to connect to #{inspect(host)} to download #{inspect(url)}"
          )

          {:error, sys_message}
        end

      {:error, {other}} ->
        Logger.bare_log(
          :error,
          "Failed to download #{inspect(url)}. Error #{inspect(other)}"
        )

        {:error, other}

      {:error, :timeout} ->
        Logger.bare_log(
          :error,
          "Timeout downloading from #{inspect(url)}. " <>
            "Request exceeded #{http_options[:timeout]}ms."
        )

        {:error, :timeout}

      # Any other failure, such as `:socket_closed_remotely`.
      {:error, reason} ->
        Logger.bare_log(
          :error,
          "Failed to download #{inspect(url)}. Error #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  defp dynamic_certificate_locations do
    [
      # Configured cacertfile
      Application.get_env(:unicode_string, :cacertfile),

      # Populated if hex package CAStore is configured. `apply/3` is used
      # deliberately: CAStore is an optional dependency, so a direct call
      # would warn at compile time when it is absent.
      if Code.ensure_loaded?(CAStore) do
        # credo:disable-for-next-line Credo.Check.Refactor.Apply
        apply(CAStore, :file_path, [])
      end,

      # Populated if hex package certifi is configured. `apply/3` is used
      # deliberately for the same reason as CAStore above.
      if Code.ensure_loaded?(:certifi) do
        # credo:disable-for-next-line Credo.Check.Refactor.Apply
        certificate_file = apply(:certifi, :cacertfile, [])
        List.to_string(certificate_file)
      end
    ]
    |> Enum.reject(&is_nil/1)
  end

  def certificate_locations do
    dynamic_certificate_locations() ++ @static_certificate_locations
  end

  @doc false
  defp certificate_store do
    certificate_locations()
    |> Enum.find(&File.exists?/1)
    |> raise_if_no_cacertfile!
    |> :erlang.binary_to_list()
  end

  defp raise_if_no_cacertfile!(nil) do
    raise RuntimeError, """
    No certificate trust store was found.
    Tried looking for: #{inspect(certificate_locations())}

    A certificate trust store is required in
    order to download locales for your configuration.

    Since unicode_string could not detect a system
    installed certificate trust store one of the
    following actions may be taken:

    1. Install the hex package `castore`. It will
       be automatically detected after recompilation.

    2. Install the hex package `certifi`. It will
       be automatically detected after recompilation.

    3. Specify the location of a certificate trust store
       by configuring it in `config.exs` or `runtime.exs`:

       config :unicode_string,
         cacertfile: "/path/to/cacertfile",
         ...

    """
  end

  defp raise_if_no_cacertfile!(file) do
    file
  end

  defp http_opts(hostname, options) do
    with {:ok, default_timeout} <-
           milliseconds_from_env(@unicode_http_timeout, @unicode_default_timeout),
         {:ok, default_connection_timeout} <-
           milliseconds_from_env(
             @unicode_http_connection_timeout,
             @unicode_default_connection_timeout
           ) do
      verify_peer? = Keyword.get(options, :verify_peer, true)
      ssl_options = https_ssl_opts(hostname, verify_peer?)
      timeout = Keyword.get(options, :timeout, default_timeout)
      connection_timeout = Keyword.get(options, :connection_timeout, default_connection_timeout)

      {:ok, [timeout: timeout, connect_timeout: connection_timeout, ssl: ssl_options]}
    end
  end

  @doc false
  def user_agent do
    "erlang httpc/unicode OTP version #{otp_version()}"
    |> String.to_charlist()
  end

  defp https_ssl_opts(hostname, verify_peer?) do
    if secure_ssl?() and verify_peer? do
      [
        verify: :verify_peer,
        cacertfile: certificate_store(),
        depth: 4,
        ciphers: preferred_ciphers(),
        versions: protocol_versions(),
        eccs: preferred_eccs(),
        reuse_sessions: true,
        server_name_indication: hostname,
        secure_renegotiate: true,
        customize_hostname_check: [
          match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
        ]
      ]
    else
      [
        verify: :verify_none,
        server_name_indication: hostname,
        secure_renegotiate: true,
        reuse_sessions: true,
        versions: protocol_versions(),
        ciphers: preferred_ciphers(),
        versions: protocol_versions()
      ]
    end
  end

  defp preferred_ciphers do
    preferred_ciphers =
      [
        # Cipher suites (TLS 1.3): TLS_AES_128_GCM_SHA256:TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256
        %{cipher: :aes_128_gcm, key_exchange: :any, mac: :aead, prf: :sha256},
        %{cipher: :aes_256_gcm, key_exchange: :any, mac: :aead, prf: :sha384},
        %{cipher: :chacha20_poly1305, key_exchange: :any, mac: :aead, prf: :sha256},

        # Cipher suites (TLS 1.2): ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:
        # ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:
        # ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384
        %{cipher: :aes_128_gcm, key_exchange: :ecdhe_ecdsa, mac: :aead, prf: :sha256},
        %{cipher: :aes_128_gcm, key_exchange: :ecdhe_rsa, mac: :aead, prf: :sha256},
        %{cipher: :aes_256_gcm, key_exchange: :ecdh_ecdsa, mac: :aead, prf: :sha384},
        %{cipher: :aes_256_gcm, key_exchange: :ecdh_rsa, mac: :aead, prf: :sha384},
        %{cipher: :chacha20_poly1305, key_exchange: :ecdhe_ecdsa, mac: :aead, prf: :sha256},
        %{cipher: :chacha20_poly1305, key_exchange: :ecdhe_rsa, mac: :aead, prf: :sha256},
        %{cipher: :aes_128_gcm, key_exchange: :dhe_rsa, mac: :aead, prf: :sha256},
        %{cipher: :aes_256_gcm, key_exchange: :dhe_rsa, mac: :aead, prf: :sha384}
      ]

    :ssl.filter_cipher_suites(preferred_ciphers, [])
  end

  defp protocol_versions do
    if otp_version() < 25 do
      [:"tlsv1.2"]
    else
      [:"tlsv1.2", :"tlsv1.3"]
    end
  end

  defp preferred_eccs do
    # TLS curves: X25519, prime256v1, secp384r1
    preferred_eccs = [:secp256r1, :secp384r1]
    :ssl.eccs() -- (:ssl.eccs() -- preferred_eccs)
  end

  # Certificates are verified unless the unsafe variable is set to something
  # other than `FALSE` or `NIL`. An empty variable counts as unset, so the
  # former name is still read.
  @doc false
  def secure_ssl? do
    value = present_env(@unicode_unsafe_https) || present_env(@legacy_unicode_unsafe_https)
    not unsafe_value?(value)
  end

  defp present_env(name) do
    value = System.get_env(name)

    if is_nil(value) or String.trim(value) == "" do
      nil
    else
      value
    end
  end

  defp unsafe_value?(nil) do
    false
  end

  defp unsafe_value?(value) do
    String.upcase(String.trim(value)) not in ["", "FALSE", "NIL"]
  end

  @doc false
  def milliseconds_from_env(name, default) do
    value = System.get_env(name, default)

    case Integer.parse(String.trim(value)) do
      {milliseconds, ""} when milliseconds > 0 ->
        {:ok, milliseconds}

      _other ->
        {:error, {:invalid_milliseconds, name, value}}
    end
  end

  # The task stops before downloading anything when a timeout is malformed.
  defp check_timeouts do
    for {name, default} <- [
          {@unicode_http_timeout, @unicode_default_timeout},
          {@unicode_http_connection_timeout, @unicode_default_connection_timeout}
        ] do
      check_timeout(milliseconds_from_env(name, default))
    end
  end

  defp check_timeout({:ok, milliseconds}) do
    milliseconds
  end

  defp check_timeout({:error, {:invalid_milliseconds, name, value}}) do
    Mix.raise("#{name} must be a positive number of milliseconds, found #{inspect(value)}")
  end

  defp https_proxy(options) do
    options[:https_proxy] ||
      Application.get_env(:unicode_string, :https_proxy) ||
      Application.get_env(:unicode, :https_proxy) ||
      System.get_env("HTTPS_PROXY") ||
      System.get_env("https_proxy")
  end

  def otp_version do
    List.to_integer(:erlang.system_info(:otp_release))
  end

  def data_path(filename) do
    priv_dir = to_string(:code.priv_dir(@app_name))
    Path.join(priv_dir, ["dictionaries/", filename])
  end
end
