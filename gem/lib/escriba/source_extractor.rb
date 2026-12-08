# frozen_string_literal: true

require "prism"

module Escriba
  # Statically extracts E18n.t calls from the source tree with Prism, deriving
  # the same keys the runtime would. This is the sole mechanism that discovers
  # the catalog: what it finds is what `escriba:dump_yml` writes to the YAML
  # files.
  #
  # Escriba keys are content-hashes of literal copy, so any call whose copy
  # (and meaning) are plain string literals is fully resolvable statically.
  # Calls with dynamic arguments can't be: they are collected in #dynamic_calls
  # so callers can report them. They still render the copy they are given, but
  # never in another locale.
  #
  # Strings from outside the scanned tree (a gem's copy, say) come in through
  # `external`: { label => Array, or a callable returning one }, each element
  # holding the arguments of an E18n.t call ({ copy:, meaning: } or plural
  # forms and meaning:). Each becomes the entry a literal E18n.t call with those
  # arguments would, with the label as its file and no line.
  class SourceExtractor
    ExtractedString = Struct.new(:key, :source_copy, :meaning, :plural, :interpolation_names, :file, :line,
      keyword_init: true)
    DynamicCall = Struct.new(:file, :line, keyword_init: true)
    FailedFile = Struct.new(:file, :message, keyword_init: true)
    # One per resolved static call site. #strings dedupes by key (a copy used in
    # ten places yields a single ExtractedString), so occurrences are tracked
    # separately for callers that care how often each key is used, or how each
    # call site names its interpolations (the key ordinalizes them, so
    # "Edit %{name}" and "Edit %{title}" are one key).
    Occurrence = Struct.new(:key, :file, :line, :interpolation_names, keyword_init: true)

    GLOB = "**/*.{rb,erb}"
    EXTERNAL_KEYS = [:copy, :meaning, *KeyDeriver::PLURAL_FORM_KEYS].freeze

    # The entry of an E18n.t(copy, meaning:) call.
    def self.singular_entry(copy, meaning)
      ExtractedString.new(
        key: KeyDeriver.for_singular(copy, meaning: meaning),
        source_copy: copy,
        meaning: meaning,
        plural: false,
        interpolation_names: KeyDeriver.interpolation_names(copy),
      )
    end

    # The entry of an E18n.t(**forms, meaning:) call; nil without an :other form.
    def self.plural_entry(forms, meaning)
      return nil unless forms.key?(:other)

      ExtractedString.new(
        key: KeyDeriver.for_plural(meaning: meaning, **forms),
        source_copy: forms.transform_keys(&:to_s),
        meaning: meaning,
        plural: true,
        interpolation_names: forms.values.flat_map { |v| KeyDeriver.interpolation_names(v) }.uniq,
      )
    end

    def initialize(paths:, external: {})
      @paths = Array(paths)
      @external = external
      @strings = nil
      @dynamic_calls = []
      @failed_files = []
      @occurrences = []
    end

    def strings
      extract
      @strings
    end

    def dynamic_calls
      extract
      @dynamic_calls
    end

    # Every resolved static call site, in source order. Unlike #strings this is
    # not deduped, so grouping by #key gives per-key usage counts.
    def occurrences
      extract
      @occurrences
    end

    # Files that couldn't be processed: Ruby with a syntax error, or an .erb
    # that doesn't compile to valid Ruby or can't be compiled at all (invalid
    # UTF-8 makes compilation raise). They are skipped — one bad file must not
    # abort the whole extraction — and reported here so callers can surface
    # them, since none of their calls are extracted.
    def failed_files
      extract
      @failed_files
    end

    private

    def extract
      return if @strings

      sink = {}
      files.each { |file| extract_file(file, sink) }
      @external.each { |label, strings| extract_external(label, strings, sink) }
      @strings = sink.values
    end

    def extract_external(label, strings, sink)
      strings = strings.call if strings.respond_to?(:call)
      unless strings.is_a?(Array)
        raise Escriba::ArgumentError, "external_strings[#{label.inspect}] must be an Array (or a callable " \
                                      "returning one), not #{strings.inspect}"
      end

      strings.each do |element|
        entry = external_entry(label, element)
        entry.file = label
        @occurrences << Occurrence.new(key: entry.key, file: label, line: nil,
          interpolation_names: entry.interpolation_names)
        sink[entry.key] ||= entry
      end
    end

    # Validated as E18n.t validates its arguments, but up front: a malformed
    # element would otherwise silently never reach the catalog.
    def external_entry(label, element)
      problem = external_problem(element)
      raise Escriba::ArgumentError, "external_strings[#{label.inspect}]: #{problem}: #{element.inspect}" if problem

      forms = element.slice(*KeyDeriver::PLURAL_FORM_KEYS)
      if forms.any?
        self.class.plural_entry(forms, element[:meaning])
      else
        self.class.singular_entry(element[:copy], element[:meaning])
      end
    end

    def external_problem(element)
      return "each string must be a Hash of E18n.t arguments" unless element.is_a?(Hash)

      unknown = element.keys - EXTERNAL_KEYS
      return "unknown key(s) #{unknown.map(&:inspect).join(", ")}" if unknown.any?

      forms = element.slice(*KeyDeriver::PLURAL_FORM_KEYS)
      return "needs a :copy or plural forms" if forms.empty? && !element.key?(:copy)
      return "cannot have both :copy and plural forms" if forms.any? && element.key?(:copy)
      return "a plural needs an :other form" if forms.any? && !forms.key?(:other)
      return "copy and plural forms must be Strings" unless element.except(:meaning).values.all?(String)

      "meaning must be a String" unless element[:meaning].nil? || element[:meaning].is_a?(String)
    end

    def files
      @paths.flat_map { |path| Dir[File.join(path, GLOB)].sort }
    end

    def extract_file(file, sink)
      result = Prism.parse(ruby_source(file))
      return syntax_error!(file, result.errors.first) unless result.success?

      result.value.accept(Visitor.new(file, sink, @dynamic_calls, @occurrences))
    rescue StandardError => e
      @failed_files << FailedFile.new(file: file, message: e.message)
    end

    def syntax_error!(file, error)
      @failed_files << FailedFile.new(file: file, message: "line #{error.location.start_line}: #{error.message}")
    end

    def ruby_source(file)
      raw = File.read(file, encoding: Encoding::UTF_8)
      return raw unless file.end_with?(".erb")

      compile_erb(raw)
    end

    # Compiles the template as Rails renders it, with ActionView's own Erubi
    # handler: plain Erubi turns block helpers (`<%= form_with ... do |f| %>`)
    # into invalid Ruby. The result goes inside a method, as Rails does, so a
    # layout's `<%= yield %>` is valid too. The `def` shares the template's
    # first line, so line numbers still match the template's.
    def compile_erb(template)
      require "action_view"
      src = ActionView::Template::Handlers::ERB::Erubi.new(template).src
      "def __escriba_template; #{src}\nend"
    end

    class Visitor < Prism::Visitor
      def initialize(file, sink, dynamic_calls, occurrences)
        @file = file
        @sink = sink
        @dynamic_calls = dynamic_calls
        @occurrences = occurrences
        super()
      end

      def visit_call_node(node)
        record(node) if e18n_t?(node)
        super # arguments may nest further E18n.t calls
      end

      private

      def e18n_t?(node)
        node.name == :t && e18n_receiver?(node.receiver)
      end

      def e18n_receiver?(receiver)
        case receiver
        when Prism::ConstantReadNode then receiver.name == :E18n
        when Prism::ConstantPathNode then receiver.name == :E18n
        else false
        end
      end

      def record(node)
        args = node.arguments&.arguments || []
        kwargs = args.last.is_a?(Prism::KeywordHashNode) ? literal_kwargs(args.last) : {}
        return dynamic!(node) if kwargs.nil?

        positional = args.grep_v(Prism::KeywordHashNode)
        meaning = kwargs[:meaning]
        forms = kwargs.slice(*KeyDeriver::PLURAL_FORM_KEYS)

        entry = if forms.any?
                  SourceExtractor.plural_entry(forms, meaning)
                elsif positional.size == 1 && (copy = literal_string(positional.first))
                  SourceExtractor.singular_entry(copy, meaning)
                end
        return dynamic!(node) unless entry

        entry.file = @file
        entry.line = node.location.start_line
        @occurrences << Occurrence.new(key: entry.key, file: @file, line: entry.line,
          interpolation_names: entry.interpolation_names)
        @sink[entry.key] ||= entry
      end

      # The string value of a node when it is fully static: a plain literal,
      # or adjacent-literal concatenation ("a " \ "b"), which Prism represents
      # as an InterpolatedStringNode whose parts are all plain literals. True
      # interpolation ("a #{x}") has non-literal parts and returns nil.
      def literal_string(node)
        case node
        when Prism::StringNode
          node.unescaped
        when Prism::InterpolatedStringNode
          parts = node.parts
          parts.map(&:unescaped).join if parts.all? { |part| part.is_a?(Prism::StringNode) }
        end
      end

      # The literal string values of the call's keyword arguments. Returns nil
      # when a keyword relevant to key derivation (a plural form or :meaning)
      # has a non-literal value; other keywords (count:, interpolations) are
      # runtime-only and simply ignored.
      def literal_kwargs(node)
        kwargs = {}
        node.elements.each do |assoc|
          next unless assoc.is_a?(Prism::AssocNode) && assoc.key.is_a?(Prism::SymbolNode)

          name = assoc.key.unescaped.to_sym
          next unless KeyDeriver::PLURAL_FORM_KEYS.include?(name) || name == :meaning

          value = literal_string(assoc.value)
          return nil unless value

          kwargs[name] = value
        end
        kwargs
      end

      def dynamic!(node)
        @dynamic_calls << DynamicCall.new(file: @file, line: node.location.start_line)
        nil
      end
    end
  end
end
