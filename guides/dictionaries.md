# Dictionaries

Thai, Lao, Khmer, Burmese, Chinese and Japanese do not put spaces between words, so the Unicode segmentation rules cannot find their word boundaries. `unicode_string` finds them with the word lists ICU uses. The lists are about 8.5 MB, so they are not part of the Hex package: you download them once with a Mix task. This guide says when they are needed, what you get without them, and how to make sure a build has them.

## When a dictionary is needed

| Break | Needs a dictionary for | Chosen by |
|---|---|---|
| `:grapheme` | nothing | |
| `:sentence` | nothing | |
| `:word` | Chinese, Japanese, Thai, Lao, Khmer and Burmese | the `:locale` option |
| `:line` | Thai, Lao, Khmer and Burmese | the script of the text, in any locale |

* **Word breaking** uses a dictionary when the `:locale` option is one of `Unicode.String.Dictionary.known_dictionary_locales/0`: `zh`, `zh-Hant`, `zh-Hant-HK`, `yue`, `yue-Hant`, `yue-Hans`, `ja`, `th`, `lo`, `km` and `my`. Chinese, Cantonese and Japanese share one dictionary.

* **Line breaking** uses the Thai, Lao, Khmer and Burmese dictionaries for text in those scripts whatever the `:locale` option is. Chinese and Japanese line breaking needs no dictionary: the rules already allow a break between ideographs.

* **Casing** and everything else in the library never uses a dictionary.

A dictionary is applied only to runs of its own script. Latin words, digits and punctuation in the same text are broken by the rules either way.

With the dictionaries, `split/2`, `stream/2`, `splitter/2`, `break/2` and `break?/2` agree. `next/2` starts afresh at the string it is given, so a call that starts inside a run of Thai, Lao, Khmer or Burmese can occasionally choose a different boundary; use `stream/2` or `splitter/2` to step through such text.

The dictionaries hold their words in Normalization Form C. Text in Form D keeps every character with its combining marks, but a decomposed word is not found in the dictionary: `"テ\u3099ータ"` is not read as データ. Normalize such text with `String.normalize(text, :nfc)` before segmenting it.

## Without the dictionaries

Nothing raises and nothing returns an error. Every function, `split/2`, `stream/2`, `next/2`, `splitter/2`, `break/2` and `break?/2` alike, falls back to the Unicode rules, and logs `No dictionary for th found` at the `:debug` level. Other languages are unaffected. In the affected scripts the answers are:

* **Thai, Lao, Khmer and Burmese line breaking** finds no break inside a run of the script, only at spaces and punctuation, so a paragraph written without spaces does not wrap.

* **Thai, Lao, Khmer and Burmese word breaking** returns pieces of one to three characters, which are fragments of words rather than words.

* **Chinese and Japanese word breaking** returns each ideograph and each Hiragana character as a word of its own. A run of Katakana stays together.

## Downloading

Run the task from your project's root:

```bash
mix unicode.string.download.dictionaries
```

It fetches the five files from the ICU repository on GitHub at a pinned ICU release, so every download gives the same files. A file that is already there and matches that release, checked by its SHA-256 hash, is not fetched again, so running the task when all five are in place needs no network access. A file that is missing, incomplete or from another release is fetched. It can run straight after `mix deps.get`, since it compiles the dependencies it needs. If any file cannot be downloaded it exits with a non-zero status naming each one, so a build step stops rather than carrying on without them. `mix help unicode.string.download.dictionaries` lists the environment variables for timeouts, proxies and certificate checks. Each dictionary is parsed the first time it is used and kept in `:persistent_term`:

| Dictionary | Memory Mb |
|---|---|
| Chinese and Japanese | 104.8 |
| Thai | 9.6 |
| Lao | 11.4 |
| Khmer | 38.8 |
| Burmese | 23.1 |

## Where the files live

The task writes into the `priv` directory of the `unicode_string` dependency, which is `deps/unicode_string/priv/dictionaries`. Every Mix environment links to that directory, so one download serves `dev`, `test` and `prod`.

* **`mix release` copies them** into the release, so download before building it. A release built without them falls back to the rules at runtime, and the task cannot be run inside a release.

* **The files go when the dependency directory is replaced**: by `mix deps.clean unicode_string`, by fetching another version of `unicode_string`, and in any fresh checkout, since `deps` is not committed. Run the task again after any of these.

## In CI and Docker

Add the task after the dependencies are fetched. In a GitHub Actions workflow:

```yaml
- name: Download the unicode_string dictionaries
  run: mix unicode.string.download.dictionaries
```

In a Dockerfile, after `mix deps.get` and before `mix release`:

```dockerfile
RUN mix deps.get --only $MIX_ENV
RUN mix unicode.string.download.dictionaries
```

A CI cache of `deps` keeps the files between runs, but a cache miss or a version change empties the directory again, so keep the step in place rather than relying on the cache. The step makes no network request when the cache has the files.
