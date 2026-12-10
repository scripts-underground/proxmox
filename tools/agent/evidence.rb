require 'json'

module AgentArtifacts
  # Registry citations name source, not its current physical position. All
  # registry readers share resolution; published consumers still see file/line.
  class SourceEvidence
    def initialize(loader)
      @loader, @cache = loader, {}
    end

    def positions(text, needle)
      found, offset = [], 0
      while (position = text.index(needle, offset))
        found << position
        offset = position + 1
      end
      found
    end

    def resolve(reference)
      unless reference.is_a?(Hash) && (reference.keys - %w[file match occurrence context]).empty? &&
             %w[file match].all? { |key| reference[key].is_a?(String) && !reference[key].empty? }
        raise Error, 'registry evidence must be an anchor {file, match}, with optional context/occurrence'
      end
      path, match = reference.values_at('file', 'match')
      context, occurrence = reference.values_at('context', 'occurrence')
      if reference.key?('context') && (!context.is_a?(String) || context.empty?)
        raise Error, "registry evidence #{path}: context must be a nonempty exact source substring"
      end
      if reference.key?('occurrence') && (!occurrence.is_a?(Integer) || !occurrence.positive?)
        raise Error, "registry evidence #{path}: occurrence must be a positive integer"
      end
      key = JSON.generate(reference.sort.to_h)
      return @cache[key].dup if @cache.key?(key)
      absolute = File.join(@loader.root, path)
      unless !path.start_with?('/') && !path.split('/').any? { |part| %w[. ..].include?(part) } &&
             File.file?(absolute) && File.realpath(absolute).start_with?(File.realpath(@loader.root) + '/')
        raise Error, "registry evidence #{path}: source file does not exist inside repository"
      end
      text = @loader.read(path)
      candidates = positions(text, match)
      raise Error, "registry evidence #{path}: missing anchor #{match.inspect}" if candidates.empty?
      if context
        contexts = positions(text, context)
        raise Error, "registry evidence #{path}: missing context for anchor #{match.inspect}" if contexts.empty?
        candidates.select! { |position| contexts.any? { |start| position >= start && position + match.length <= start + context.length } }
        raise Error, "registry evidence #{path}: anchor #{match.inspect} not found within context" if candidates.empty?
      end
      if occurrence
        position = candidates[occurrence - 1]
        raise Error, "registry evidence #{path}: occurrence #{occurrence} missing for anchor #{match.inspect} (#{candidates.size} matches)" unless position
      else
        unless candidates.size == 1
          raise Error, "registry evidence #{path}: ambiguous anchor #{match.inspect} (#{candidates.size} matches); add exact context or occurrence"
        end
        position = candidates.first
      end
      @cache[key] = {'file' => path, 'line' => text[0...position].count("\n") + 1}
      @cache[key].dup
    end
  end
end
