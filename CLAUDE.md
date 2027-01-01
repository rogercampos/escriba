# Escriba

## About this library

- Escriba is a translations gem for Rails, without translation keys: copy is written in source (`E18n.t("Save", meaning: "to store")`), its key is a hash derived from the copy, and translations live in one YAML file per locale (`config/locales/escriba.<locale>.yml`), generated from the source by `escriba:dump_yml` and verified by `escriba:check`. Underneath it is still Rails I18n. There is no database and no UI. `README.md` describes it.
- It is used from git `main`, so what is pushed to `main` is what users get at their next `bundle update escriba`: a breaking change to the public API is called out in the commit.
- Layout: `gem/` is the gem (`escriba.gemspec`, `lib/escriba/`, `lib/tasks/`, `test/`); `dummy/` is a Rails app that uses it, for integration tests; `config/ci.rb` and `bin/` are repo tooling at the root. Each of `gem/` and `dummy/` has its own `Gemfile` and committed `Gemfile.lock`; the Ruby is the root `.ruby-version`.

## Running it

- Full verification: `bin/ci` (steps in `config/ci.rb`, run from `gem/`): gem tests, then the dummy app's tests.
- Gem tests: `cd gem && bundle exec rake test`. Dummy app tests: `cd gem && bundle exec rake test_dummy`.
- One gem test file: `cd gem && bundle exec ruby -Itest test/test_check.rb`.
- The dummy app in a browser: `cd dummy && bin/rails server` (port 3001 unless `PORT` says otherwise).
- Coverage: `bin/coverage` runs both suites, merged into one report (`gem/test/simplecov_setup.rb`), and leaves it in `coverage/.resultset.json` (and `gem/coverage/`).
- Known vulnerabilities in the locked gems (not a `bin/ci` step): `cd gem && bundle exec bundler-audit check --update` for the gem's lockfile, `bundle exec bundler-audit check ../dummy` for the dummy app's. `--update` downloads the advisory database, so it needs the network.
- A second checkout for an isolated run: `bin/setup-worktree DIR --id ID [--provision]`, run from the main checkout. It resets an existing worktree at DIR to `origin/main`, discarding what was there.

## Changing it

- Public API: `E18n.t`, `Escriba.configure` (the options in `lib/escriba/configuration.rb`), what `lib/escriba.rb` offers for an app's own checks (`Escriba.source_extractor`, `Escriba.catalog`, `Escriba.catalog_dir`), the rake tasks `escriba:dump_yml`, `escriba:check` and `escriba:stats`, and the `escriba:install` generator.
- A key is a hash of the copy, its `meaning:` and its interpolations (`lib/escriba/key_deriver.rb`). Changing how it is derived changes users' keys, and their next dump drops the translations under the old ones. `test/test_key_deriver.rb` pins known keys.
- One definition each: the YAML files' format and what counts as a filled-in value in `YmlFormat`, what counts as translated in `Catalog.translated?`. `E18n.t` and `SourceExtractor` must agree on which calls are valid.
- A new configuration option goes in `Configuration` (with its default), the generator's template (`lib/generators/escriba/install/templates/escriba.rb`) and the Configuration section of `README.md`. A new check goes in `Escriba::Check`, and in the list of what `escriba:check` fails on in `README.md`.
- After changing copy in the dummy app, run `cd dummy && bin/rails escriba:dump_yml`; `dummy/test/integration/rake_tasks_test.rb` asserts the string and untranslated counts.
