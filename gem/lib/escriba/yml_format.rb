# frozen_string_literal: true

require "yaml"

module Escriba
  # The single definition of the on-disk YAML catalog format
  # (config/locales/escriba.<locale>.yml with entries under "<locale>:
  # escriba:"). Three parties must agree on it — the dumper writes it (and
  # reads back the values it keeps), the check reads it, and the I18n backend
  # looks entries up through the same namespace — so they all reference these
  # instead of their own copies.
  module YmlFormat
    NAMESPACE = "escriba"
    FILE_GLOB = "#{NAMESPACE}.*.yml"
    FILE_RE = /\A#{NAMESPACE}\.(?<locale>.+)\.yml\z/

    module_function

    def file_name(locale)
      "#{NAMESPACE}.#{locale}.yml"
    end

    def locale_of(file)
      File.basename(file)[FILE_RE, :locale]
    end

    # The {key => value} entries of a dump file. These files are hand-edited
    # (that's the workflow), so parse errors must name the file — and aliases,
    # which a human may legitimately use, are allowed. A file under another
    # top-level key (copied from another locale's, say), or whose entries are
    # not a map under "<locale>: escriba:" (a lost indent, or no space after a
    # colon), is an error too: taken as empty, the next dump would erase its
    # values.
    def entries(file)
      locale = locale_of(file)
      data = YAML.safe_load(File.read(file, encoding: Encoding::UTF_8), aliases: true) || {}
      unless data.is_a?(Hash) && (data.empty? || data.key?(locale))
        raise Escriba::InvalidDumpFile, "#{file}: the top-level key must be #{locale.inspect}"
      end

      return {} if data.empty? || data == { locale => nil }

      catalog = data[locale]
      entries = catalog.is_a?(Hash) && catalog.key?(NAMESPACE) ? catalog[NAMESPACE] || {} : nil
      unless entries.is_a?(Hash)
        raise Escriba::InvalidDumpFile,
          "#{file}: the entries must be a map of keys to values under #{locale.inspect} > #{NAMESPACE.inspect}"
      end

      entries
    rescue Psych::Exception => e
      raise Escriba::InvalidDumpFile, "#{file}: #{e.message}"
    end
  end
end
