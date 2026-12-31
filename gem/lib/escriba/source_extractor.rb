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
  # never in another locale. So are the calls E18n.t itself rejects, such as a
  # plural without `count:`.
  class SourceExtractor
    ExtractedString = Struct.new(:key, :source_copy, :meaning, :plural, :interpolation_names, :file, :line,
      keyword_init: true)
    DynamicCall = Struct.new(:file, :line, keyword_init: true)
    # A validation message written as a bare string instead of through E18n.t.
    BareMessage = Struct.new(:file, :line, keyword_init: true)
    # A validation message whose E18n.t call runs when the class loads.
    LoadTimeMessage = Struct.new(:file, :line, keyword_init: true)
    FailedFile = Struct.new(:file, :message, keyword_init: true)
    # One per resolved static call site. #strings dedupes by key (a copy used in
    # ten places yields a single ExtractedString), so occurrences are tracked
    # separately for callers that care how often each key is used, or how each
    # call site names its interpolations (the key ordinalizes them, so
    # "Edit %{name}" and "Edit %{title}" are one key).
    Occurrence = Struct.new(:key, :file, :line, :interpolation_names, keyword_init: true)

    GLOB = "**/*.{rb,erb,rake}"

    # paths: directories, searched for GLOB, or single files.
    def initialize(paths:)
      @paths = Array(paths)
      @strings = nil
      @dynamic_calls = []
      @bare_validation_messages = []
      @load_time_validation_messages = []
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

    # Validation messages that never go through E18n.t, so nothing extracts them
    # and every locale shows them as written: `errors.add(:name, "is taken")`
    # and `validates :name, presence: { message: "is needed" }`.
    def bare_validation_messages
      extract
      @bare_validation_messages
    end

    # Validation messages whose E18n.t call runs once, when the class loads, so
    # every locale shows them in the one that was current then:
    # `validates :name, presence: { message: E18n.t("is needed") }`. In a lambda
    # the call runs on each validation.
    def load_time_validation_messages
      extract
      @load_time_validation_messages
    end

    # Every resolved static call site, in source order. Unlike #strings this is
    # not deduped, so grouping by #key gives per-key usage counts.
    def occurrences
      extract
      @occurrences
    end

    # Groups of strings that are the same source text under different meanings.
    def strings_sharing_copy
      strings.group_by(&:source_copy).values.select { |group| group.size > 1 }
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
      @strings = sink.values
    end

    def files
      @paths.flat_map { |path| File.file?(path) ? [path.to_s] : files_in(path) }.uniq
    end

    # The directory goes in `base:`, not in the pattern: its name may have glob
    # characters ("shop [v2]"), and as a pattern it would match nothing.
    def files_in(dir)
      Dir.glob(GLOB, base: dir).sort.map { |file| File.join(dir, file) }
    end

    def extract_file(file, sink)
      result = Prism.parse(ruby_source(file))
      return syntax_error!(file, result.errors.first) unless result.success?

      result.value.accept(Visitor.new(file, sink, @dynamic_calls, @occurrences, @bare_validation_messages,
        @load_time_validation_messages))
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
      # `validates`, `validates!`, `validates_with`, `validates_length_of`...
      VALIDATION_MACRO = /\Avalidates(?:!|_\w+)?\z/
      # The validation options that hold a message.
      MESSAGE_OPTIONS = %w[message too_short too_long wrong_length].freeze

      def initialize(file, sink, dynamic_calls, occurrences, bare_validation_messages, load_time_validation_messages)
        @file = file
        @sink = sink
        @dynamic_calls = dynamic_calls
        @occurrences = occurrences
        @bare_validation_messages = bare_validation_messages
        @load_time_validation_messages = load_time_validation_messages
        super()
      end

      def visit_call_node(node)
        record(node) if e18n_t?(node)
        validation_messages(node).each { |message| check_message(message, macro: validation_macro?(node)) }
        super # arguments may nest further E18n.t calls
      end

      private

      # The nodes a call passes as validation messages, whatever they are.
      def validation_messages(node)
        args = node.arguments&.arguments || []
        if node.name == :add && node.receiver.is_a?(Prism::CallNode) && node.receiver.name == :errors
          [args[1], *message_options(args.last)].compact
        elsif validation_macro?(node)
          message_options(args.last)
        else
          []
        end
      end

      def validation_macro?(node)
        node.name.match?(VALIDATION_MACRO)
      end

      # The message options in a call's keywords, at any depth: they go next to
      # the attributes (`validates_length_of :name, message: "..."`) or inside
      # one validation's own options (`length: { too_long: "..." }`).
      def message_options(node)
        return [] unless node.is_a?(Prism::KeywordHashNode) || node.is_a?(Prism::HashNode)

        node.elements.grep(Prism::AssocNode).flat_map do |assoc|
          next message_options(assoc.value) if assoc.value.is_a?(Prism::HashNode)

          assoc.key.is_a?(Prism::SymbolNode) && MESSAGE_OPTIONS.include?(assoc.key.unescaped) ? [assoc.value] : []
        end
      end

      # macro: whether the message is an option of `validates`, whose arguments
      # are evaluated when the class loads. Those of `errors.add` are evaluated
      # on each call, so there a plain E18n.t is right.
      def check_message(message, macro:)
        if text_literal?(message)
          @bare_validation_messages << BareMessage.new(file: @file, line: message.location.start_line)
        elsif macro && calls_e18n_t?(message)
          @load_time_validation_messages << LoadTimeMessage.new(file: @file, line: message.location.start_line)
        end
      end

      # Whether evaluating a node calls E18n.t. What is inside a lambda or a
      # block (`proc { ... }`) runs later.
      def calls_e18n_t?(node)
        case node
        when Prism::LambdaNode, Prism::BlockNode then false
        else
          (node.is_a?(Prism::CallNode) && e18n_t?(node)) ||
            node.compact_child_nodes.any? { |child| calls_e18n_t?(child) }
        end
      end

      # Whether a node is a string with words of its own. `"#{a}: #{b}"` has
      # none: what it shows comes from somewhere else.
      def text_literal?(node)
        case node
        when Prism::StringNode
          node.unescaped.scrub("").gsub(KeyDeriver::INTERPOLATION_REGEX, "").match?(/[[:alpha:]]/)
        when Prism::InterpolatedStringNode
          node.parts.any? { |part| text_literal?(part) }
        else
          false
        end
      end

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
                  plural_entry(forms, meaning) if positional.empty? && count_given?(args.last)
                elsif positional.size == 1 && (copy = literal_string(positional.first))
                  singular_entry(copy, meaning)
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

      # Whether the call passes `count:`, without which a plural raises at
      # runtime. A `**splat` may carry it, so it gets the benefit of the doubt.
      def count_given?(node)
        node.elements.any? do |element|
          element.is_a?(Prism::AssocSplatNode) ||
            (element.key.is_a?(Prism::SymbolNode) && element.key.unescaped == "count")
        end
      end

      def singular_entry(copy, meaning)
        ExtractedString.new(
          key: KeyDeriver.for_singular(copy, meaning: meaning),
          source_copy: copy,
          meaning: meaning,
          plural: false,
          interpolation_names: KeyDeriver.interpolation_names(copy),
        )
      end

      def plural_entry(forms, meaning)
        return nil unless forms.key?(:other)

        ExtractedString.new(
          key: KeyDeriver.for_plural(meaning: meaning, **forms),
          source_copy: forms.transform_keys(&:to_s),
          meaning: meaning,
          plural: true,
          interpolation_names: forms.values.flat_map { |v| KeyDeriver.interpolation_names(v) }.uniq,
        )
      end

      def dynamic!(node)
        @dynamic_calls << DynamicCall.new(file: @file, line: node.location.start_line)
        nil
      end
    end
  end
end
