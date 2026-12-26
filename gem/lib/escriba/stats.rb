# frozen_string_literal: true

module Escriba
  # The report `escriba:stats` prints: what the source uses and how much of it
  # is translated.
  class Stats
    RULE = "-" * 72
    LABEL_LENGTH = 70

    # extractor: a SourceExtractor over the app's source.
    # catalog:   the Catalog of its strings.
    # top:       how many entries the ranked lists show.
    def initialize(extractor:, catalog:, top: 15)
      @extractor = extractor
      @catalog = catalog
      @top = top
    end

    def to_s
      title = ["=" * 72, "Escriba translation statistics (from static extraction)", "=" * 72].join("\n")
      sections = [counters, coverage, most_used, meanings, shared_copies, dynamic_calls, failed_files].compact

      [title, *sections].join("\n\n") + "\n\n"
    end

    private

    def strings
      @extractor.strings
    end

    def section(title, lines, none: nil)
      [title, RULE, *(lines.empty? ? ["  (#{none})"] : lines)].join("\n")
    end

    def counters
      plural = strings.count(&:plural)
      counts = {
        "Distinct keys (unique copies)" => strings.size,
        "Total call sites (usages)" => @extractor.occurrences.size,
        "Reused copies (used > once)" => usages.count { |_, n| n > 1 },
        "With a meaning string" => strings.count(&:meaning),
        "With interpolation" => strings.count { |string| string.interpolation_names.any? },
        "Plural forms" => plural,
        "Singular forms" => strings.size - plural,
        "Dynamic calls (not extracted)" => @extractor.dynamic_calls.size,
        "Files that failed to parse" => @extractor.failed_files.size,
        "Source files with a usage" => @extractor.occurrences.map(&:file).uniq.size,
      }
      section("Counters", counts.map { |name, count| format("  %-30s: %d", name, count) })
    end

    def coverage
      lines = @catalog.coverage.map do |locale, (translated, total)|
        percent = total.zero? ? 100.0 : translated * 100.0 / total
        format("  %-8s %5d / %-5d %5.1f%%", locale, translated, total, percent)
      end
      section("Translated, per locale (from config/locales/escriba.<locale>.yml)", lines, none: "no other locale")
    end

    def most_used
      by_key = strings.to_h { |string| [string.key, string] }
      ranked = usages.any? { |_, n| n > 1 } ? usages.sort_by { |key, n| [-n, label(by_key[key])] }.first(@top) : []

      section("Most-used copies (top #{@top})", ranked.map { |key, n| format("  %4d×  %s", n, label(by_key[key])) },
        none: "no copy is used more than once")
    end

    def meanings
      with_meaning = strings.select(&:meaning).sort_by { |string| label(string) }
      section("Copies using a meaning string (#{with_meaning.size})",
        with_meaning.flat_map { |string| ["  #{label(string)}", meaning_line(string)] }, none: "none")
    end

    # The cases `meaning:` exists for, since they resolve to distinct keys.
    def shared_copies
      groups = @extractor.strings_sharing_copy
      section("Copies sharing source text under different meanings (#{groups.size})",
        groups.flat_map { |group| ["  #{label(group.first)}", *group.map { |string| meaning_line(string) }] },
        none: "none")
    end

    def dynamic_calls
      calls = @extractor.dynamic_calls.sort_by { |call| [call.file, call.line] }
      section("Dynamic calls — cannot be analyzed (#{calls.size})",
        calls.map { |call| "  #{call.file}:#{call.line}" },
        none: "none — every E18n.t call has a statically derivable copy")
    end

    def failed_files
      failed = @extractor.failed_files
      return if failed.empty?

      section("Files that could not be parsed (#{failed.size})", failed.map { |file| "  #{file.file}: #{file.message}" })
    end

    # { key => number of call sites }
    def usages
      @usages ||= @extractor.occurrences.map(&:key).tally
    end

    def meaning_line(string)
      "      meaning: #{string.meaning.inspect}"
    end

    # A short, single-line label for a string.
    def label(string)
      text = string.plural ? string.source_copy.fetch("other") : string.source_copy
      text = KeyDeriver.normalize_whitespace(text)
      text = "#{text[0, LABEL_LENGTH - 3]}..." if text.length > LABEL_LENGTH
      string.plural ? "#{text} (plural)" : text
    end
  end
end
