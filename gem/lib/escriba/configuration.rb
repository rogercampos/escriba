# frozen_string_literal: true

module Escriba
  class Configuration
    attr_accessor :dev_locale
    attr_writer :available_locales
    # Strings from outside the app's source, for the catalog: { label => Array,
    # or a callable returning one }, each element the arguments of an E18n.t
    # call ({ copy:, meaning: } or { one:, other:, meaning: }). Callables are
    # evaluated when the strings are extracted.
    attr_reader :external_strings

    def initialize
      @dev_locale = :en
      @available_locales = nil
      @external_strings = {}
    end

    def available_locales
      return @available_locales if @available_locales
      return I18n.available_locales if defined?(I18n)

      [dev_locale]
    end
  end
end
