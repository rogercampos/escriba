# frozen_string_literal: true

require "i18n"
require "i18n/backend/simple"
require "i18n/backend/pluralization"
require "i18n/backend/fallbacks"
require_relative "yml_format"

module Escriba
  # Rails' Simple backend, with Escriba's lookups answered as follows:
  #
  # - the dev locale serves the copy written at the E18n.t call site, always;
  # - every other locale serves its config/locales/escriba.<locale>.yml file,
  #   which Rails loads like any other locale file. An entry that is blank or
  #   not a string counts as missing, so I18n's fallback chain applies (pt-BR
  #   to pt, or whatever the app configures);
  # - when no locale in the chain has a value, the copy at the call site is
  #   served, whether or not the chain includes the dev locale. An E18n.t call
  #   never shows "Translation missing", however the app sets up I18n.
  class Backend < I18n::Backend::Simple
    include I18n::Backend::Pluralization
    include I18n::Backend::Fallbacks

    NAMESPACE = Escriba::YmlFormat::NAMESPACE.to_sym
    KEY_PREFIX = "#{NAMESPACE}.".freeze

    def translate(locale, key, options = I18n::EMPTY_HASH)
      return super unless Thread.current[:escriba_source] && escriba_key?(key) && !options[:fallback_in_progress]

      # The source copy is always there, so a `default:` never has a say.
      options = options.except(:default)
      catch(:exception) { return super(locale, key, options) }
      super(Escriba.config.dev_locale.to_sym, key, options.merge(fallback: false))
    end

    def lookup(locale, key, scope = [], options = {})
      keys = I18n.normalize_keys(locale, key, scope, options[:separator])
      # keys is [locale, *path]; for Escriba lookups path is [:escriba, :<hash>]
      return super unless keys.size == 3 && keys[1] == NAMESPACE

      if locale.to_sym == Escriba.config.dev_locale.to_sym
        with_one_form(Thread.current[:escriba_source])
      else
        with_one_form(file_value(super))
      end
    end

    protected

    # The dev locale may be one the app doesn't offer (source copy in English,
    # an app only in Spanish and Catalan). I18n refuses to look up the plural
    # rule of such a locale, so its forms are picked with I18n's default rule.
    def pluralizer(locale)
      super if I18n.locale_available?(locale)
    end

    private

    def escriba_key?(key)
      key.is_a?(Symbol) && key.start_with?(KEY_PREFIX)
    end

    # The files are edited by hand, so only well-formed values are served:
    # blank skeleton entries, blank plural forms and YAML-typed scalars (an
    # unquoted `123` or `yes`) count as missing. A plural without a usable
    # `other` form counts as missing as a whole, since `other` is what a count
    # shows when its own form is missing. `escriba:check` reports the malformed
    # ones.
    def file_value(value)
      case value
      when String
        value if YmlFormat.text?(value)
      when Hash
        forms = value.select { |_, form| YmlFormat.text?(form) }
        forms.key?(:other) ? forms : nil
      end
    end

    # A plural that lacks `one` gets its `other` form there. I18n falls back to
    # `other` by itself only in a locale with a plural rule (rails-i18n's, for
    # instance); without one it asks for `one` when the count is 1, and raises
    # if it isn't there.
    def with_one_form(value)
      value.is_a?(Hash) ? { one: value[:other], **value } : value
    end
  end
end
