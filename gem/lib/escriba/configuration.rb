# frozen_string_literal: true

module Escriba
  class Configuration
    DEFAULT_SOURCE_PATHS = %w[app lib].freeze

    attr_accessor :dev_locale
    attr_writer :available_locales

    # Where the source copy is: directories or files, relative to the app's
    # root. nil means DEFAULT_SOURCE_PATHS, those of them the app has.
    attr_writer :source_paths

    # Whether escriba:check fails on untranslated entries. Off by default: they
    # show the source copy.
    attr_accessor :require_complete_translations

    # Whether escriba:check fails on validation messages that don't reach every
    # locale: bare strings, and options of `validates` that call E18n.t outside
    # a lambda, once, when the class loads. On by default.
    attr_accessor :check_validation_messages

    # Whether escriba:check fails when one source text is used under more than
    # one meaning. Off by default: telling them apart is what `meaning:` is for,
    # but an app may prefer one translation per text.
    attr_accessor :single_meaning_per_copy

    def initialize
      @dev_locale = :en
      @available_locales = nil
      @source_paths = nil
      @require_complete_translations = false
      @check_validation_messages = true
      @single_meaning_per_copy = false
    end

    def source_paths
      @source_paths || DEFAULT_SOURCE_PATHS
    end

    # A configured path that doesn't exist is an error: read as empty, its
    # strings would look gone and the next dump would drop their translations.
    def absolute_source_paths(root)
      paths = Array(source_paths).map { |path| File.expand_path(path.to_s, root.to_s) }
      missing = paths.reject { |path| File.exist?(path) }
      return paths - missing if @source_paths.nil? || missing.empty?

      raise Escriba::Error, "config.source_paths has paths that don't exist: #{missing.join(", ")}"
    end

    def available_locales
      return @available_locales if @available_locales
      return I18n.available_locales if defined?(I18n)

      [dev_locale]
    end
  end
end
