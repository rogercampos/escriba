# frozen_string_literal: true

namespace :escriba do
  desc "Write config/locales/escriba.<locale>.yml for every translated locale: an entry for each " \
       "E18n.t string in the source, keeping the values already there. Writes nothing if a source file " \
       "can't be parsed"
  task dump_yml: :environment do
    extractor = Escriba.source_extractor

    # The strings of a file that can't be parsed are unknown, not gone: dumping
    # without them would drop their translations from every locale.
    if extractor.failed_files.any?
      abort(["escriba:dump_yml wrote nothing: these files can't be parsed, and the translations of their strings " \
             "would be lost. Fix them and run it again:",
             *extractor.failed_files.map { |failure| "  - #{failure.file}: #{failure.message}" }, ""].join("\n"))
    end

    puts Escriba::YmlDumper.new(dir: Escriba.catalog_dir, extracted: extractor.strings).dump!

    extractor.dynamic_calls.each do |call|
      warn "escriba: skipped dynamic E18n.t call at #{call.file}:#{call.line} (copy not statically derivable)"
    end
  end

  desc "Verify the translation catalog: every E18n.t call extractable, config/locales/escriba.*.yml " \
       "up to date with the source, and every value servable. Fails with the list of problems"
  task check: :environment do
    extractor = Escriba.source_extractor
    check = Escriba::Check.new(extractor: extractor, dir: Escriba.catalog_dir, root: Escriba.root)

    if check.ok?
      coverage = Escriba.catalog(extractor).coverage
      untranslated = coverage.values.sum { |translated, total| total - translated }
      puts "escriba:check OK: #{extractor.strings.size} strings, #{untranslated} untranslated entry(ies) " \
           "across #{coverage.size} locale(s)."
    else
      abort(["escriba:check FAILED:", *check.problems.map { |problem| "  - #{problem}" }, ""].join("\n"))
    end
  end

  desc "Report statistics about extracted translations (set TOP=n to size the ranked lists)"
  task stats: :environment do
    extractor = Escriba.source_extractor
    puts Escriba::Stats.new(extractor: extractor, catalog: Escriba.catalog(extractor), top: ENV.fetch("TOP", 15).to_i)
  end
end
