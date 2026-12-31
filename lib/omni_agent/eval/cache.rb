require "digest"
require "fileutils"
require "json"

module OmniAgent
  class Eval
    module Cache
      def self.fetch(key)
        return yield unless OmniAgent.configuration.eval_cache_enabled

        store = read_store
        return store[key] if store.key?(key)

        result = yield
        store[key] = result
        write_store(store)
        result
      end

      def self.key_for(agent:, run_alias:, input:, context:)
        config = OmniAgent.configuration

        Digest::SHA256.hexdigest(JSON.generate(
          agent: agent.class.name,
          run_alias: run_alias,
          input: input,
          context: context,
          provider: agent.provider.class.name,
          model: agent.provider.model,
          options: agent.class.configured_model_options,
          defaults: [ config.default_provider, config.default_model ],
          gem_version: OmniAgent::VERSION,
          sources: sources_digest
        ))
      end

      def self.sources_digest
        return unless defined?(Rails) && Rails.respond_to?(:root) && Rails.root

        root = Rails.root.join("app", "agents").to_s
        files = Dir.glob("**/*", base: root).sort.select { |path| File.file?(File.join(root, path)) }
        Digest::SHA256.hexdigest(files.map { |path| "#{path}:#{Digest::SHA256.file(File.join(root, path)).hexdigest}" }.join("\n"))
      end
      private_class_method :sources_digest

      def self.clear!
        File.delete(path) if File.exist?(path)
      end

      def self.path
        OmniAgent.configuration.eval_cache_path
      end

      def self.read_store
        return {} unless File.exist?(path)

        JSON.parse(File.read(path))
      rescue JSON::ParserError
        {}
      end

      def self.write_store(store)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, JSON.generate(store))
      end
    end
  end
end
