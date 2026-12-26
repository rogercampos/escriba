# frozen_string_literal: true

require "pathname"
require_relative "yml_format"

module Escriba
  # The strings in the source against their translations in the YAML files: what
  # is translated in each locale and what isn't.
  #
  #   Escriba.catalog.untranslated(:es) # => [ExtractedString, ...]
  class Catalog
    # dir:     where the escriba.<locale>.yml files live.
    # strings: the SourceExtractor::ExtractedString entries.
    def initialize(dir:, strings:)
      @dir = Pathname.new(dir)
      @strings = strings
    end

    # The one definition of "translated": a singular has text, and a plural has
    # text in every form its locale uses, "other" included. When the locale
    # declares no forms (Escriba.plural_forms is nil), those are the source's.
    #
    # The backend is more lenient with a half-filled plural: it serves "other"
    # for the forms still blank. That is the best it can show, not a finished
    # translation.
    def self.translated?(entry, value, plural_forms: nil)
      return YmlFormat.text?(value) unless entry.plural
      return false unless value.is_a?(Hash)

      forms = value.transform_keys(&:to_s)
      needed = (plural_forms || entry.source_copy.keys).map(&:to_s) | ["other"]
      needed.all? { |form| YmlFormat.text?(forms[form]) }
    end

    # The strings `locale` has no complete translation for, those without an
    # entry in its file included.
    def untranslated(locale)
      values = entries(locale)
      plural_forms = Escriba.plural_forms(locale)

      @strings.reject { |entry| self.class.translated?(entry, values[entry.key], plural_forms: plural_forms) }
    end

    # { locale => [translated, total] } for every translated locale.
    def coverage
      Escriba.translated_locales.to_h do |locale|
        [locale, [@strings.size - untranslated(locale).size, @strings.size]]
      end
    end

    private

    def entries(locale)
      path = @dir.join(YmlFormat.file_name(locale))
      path.exist? ? YmlFormat.entries(path.to_s) : {}
    end
  end
end
