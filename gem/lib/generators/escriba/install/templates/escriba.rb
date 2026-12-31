# frozen_string_literal: true

Escriba.configure do |config|
  # The locale of the copy written in source code. Defaults to :en. It is
  # always served from the code itself; every other locale from
  # config/locales/escriba.<locale>.yml.
  # config.dev_locale = :en

  # The locales the app supports, the dev locale included: escriba:dump_yml
  # writes one file for each of the others. Defaults to I18n.available_locales.
  # config.available_locales = %i[en es]

  # Where the source copy is: directories or files, relative to Rails.root.
  # config.source_paths = %w[app lib]

  # Make escriba:check fail on untranslated entries, which otherwise show the
  # source copy.
  # config.require_complete_translations = true

  # Let validation messages be bare strings, which can't be translated, or call
  # E18n.t outside a lambda in `validates`, which translates them only once,
  # when the class loads. escriba:check fails on both by default.
  # config.check_validation_messages = false

  # Make escriba:check fail when one source text has more than one meaning.
  # config.single_meaning_per_copy = true
end
