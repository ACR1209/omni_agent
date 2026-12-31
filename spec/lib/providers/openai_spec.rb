require_relative "../../spec_helper"
require "active_support"
require "webmock/rspec"
require_relative "../../../lib/omni_agent"
require_relative "../../../lib/omni_agent/providers/base"
require_relative "../../../lib/omni_agent/providers/response"
require_relative "../../../lib/omni_agent/providers/openai"
require_relative "../../../lib/omni_agent/tool/schema_builder"
require_relative "../../../lib/omni_agent/tool"

RSpec.describe OmniAgent::Providers::OpenAI do
  it "sends the expected payload to the client and parses the response" do
    messages = [ { role: "user", content: "Hello" } ]
    raw_response = {
      "choices" => [
        { "message" => { "content" => "Hi there" } }
      ]
    }

    completions = double("completions")
    chat = double("chat", completions: completions)
    client_instance = instance_double(OpenAI::Client, chat: chat)
    allow(OpenAI::Client).to receive(:new)
      .with(api_key: "token")
      .and_return(client_instance)
    expect(completions).to receive(:create)
      .with(model: "gpt-test", messages: messages)
      .and_return(raw_response)

    result = described_class.new(api_key: "token", model: "gpt-test").chat(messages: messages)

    expect(result).to be_a(OmniAgent::Providers::Response)
    expect(result.content).to eq("Hi there")
    expect(result.raw_response).to eq(raw_response)
    expect(result.raw_request).to eq(model: "gpt-test", messages: messages)
  end

  it "passes content-part arrays through untouched" do
    messages = [ { role: "user", content: [
      { type: "text", text: "Read this" },
      { type: "image_url", image_url: { url: "data:image/png;base64,AAAA" } }
    ] } ]

    completions = double("completions")
    allow(OpenAI::Client).to receive(:new).and_return(instance_double(OpenAI::Client, chat: double("chat", completions: completions)))
    expect(completions).to receive(:create)
      .with(model: "gpt-test", messages: messages)
      .and_return({ "choices" => [ { "message" => { "content" => "ok" } } ] })

    described_class.new(api_key: "token", model: "gpt-test").chat(messages: messages)
  end

  describe "#embed" do
    def stub_embeddings(api_key: "token")
      embeddings = double("embeddings")
      client_instance = instance_double(OpenAI::Client, embeddings: embeddings)
      allow(OpenAI::Client).to receive(:new).with(api_key: api_key).and_return(client_instance)
      embeddings
    end

    def embedding_response(*vectors)
      double("response", data: vectors.map { |vector| double("embedding", embedding: vector) })
    end

    it "returns one vector per input text, in order" do
      embeddings = stub_embeddings
      expect(embeddings).to receive(:create)
        .with(input: [ "first", "second" ], model: "text-embedding-3-small")
        .and_return(embedding_response([ 0.1, 0.2 ], [ 0.3, 0.4 ]))

      vectors = described_class.new(api_key: "token").embed([ "first", "second" ])

      expect(vectors).to eq([ [ 0.1, 0.2 ], [ 0.3, 0.4 ] ])
    end

    it "uses the given embedding model instead of the chat model" do
      embeddings = stub_embeddings
      expect(embeddings).to receive(:create)
        .with(input: [ "text" ], model: "text-embedding-3-large")
        .and_return(embedding_response([ 0.5 ]))

      described_class.new(api_key: "token", model: "gpt-test").embed([ "text" ], model: "text-embedding-3-large")
    end

    it "wraps client errors in OmniAgent::Error" do
      allow(stub_embeddings).to receive(:create).and_raise(StandardError.new("boom"))

      expect {
        described_class.new(api_key: "token").embed([ "text" ])
      }.to raise_error(OmniAgent::Error, /Error during OpenAI embed: boom/)
    end
  end

  it "supports structured output" do
    expect(described_class.new(api_key: "token").supports_structured_output?).to be(true)
  end

  it "uses gpt-4o-mini as the default model" do
    provider = described_class.new(api_key: "token")

    expect(provider.model).to eq("gpt-4o-mini")
  end

  it "forwards extra model options like temperature into the payload" do
    messages = [ { role: "user", content: "Hello" } ]

    completions = double("completions")
    chat = double("chat", completions: completions)
    client_instance = instance_double(OpenAI::Client, chat: chat)
    allow(OpenAI::Client).to receive(:new)
      .with(api_key: "token")
      .and_return(client_instance)
    expect(completions).to receive(:create)
      .with(model: "gpt-test", messages: messages, temperature: 0.3)
      .and_return({ "choices" => [ { "message" => { "content" => "Hi" } } ] })

    described_class.new(api_key: "token", model: "gpt-test").chat(messages: messages, temperature: 0.3)
  end

  it "sends an output schema as a json_schema response_format" do
    messages = [ { role: "user", content: "Extract" } ]
    output_schema = OmniAgent::Schema.build do
      string :name
      number :total
    end

    completions = double("completions")
    chat = double("chat", completions: completions)
    client_instance = instance_double(OpenAI::Client, chat: chat)
    allow(OpenAI::Client).to receive(:new)
      .with(api_key: "token")
      .and_return(client_instance)
    expect(completions).to receive(:create)
      .with(
        model: "gpt-test",
        messages: messages,
        response_format: {
          type: "json_schema",
          json_schema: { name: "structured_output", schema: output_schema.json_schema, strict: true }
        }
      )
      .and_return({ "choices" => [ { "message" => { "content" => "{}" } } ] })

    described_class.new(api_key: "token", model: "gpt-test").chat(messages: messages, output_schema: output_schema)
  end

  it "disables strict mode when the output schema has optional fields" do
    output_schema = OmniAgent::Schema.build do
      string :name
      string :nickname, required: false
    end

    completions = double("completions")
    chat = double("chat", completions: completions)
    allow(OpenAI::Client).to receive(:new).and_return(instance_double(OpenAI::Client, chat: chat))
    expect(completions).to receive(:create)
      .with(hash_including(response_format: hash_including(json_schema: hash_including(strict: false))))
      .and_return({ "choices" => [ { "message" => { "content" => "{}" } } ] })

    described_class.new(api_key: "token", model: "gpt-test")
      .chat(messages: [ { role: "user", content: "Extract" } ], output_schema: output_schema)
  end

  it "raises when messages contain invalid roles" do
    provider = described_class.new(api_key: "token", model: "gpt-test")

    expect {
      provider.chat(messages: [ { role: "invalid", content: "Hello" } ])
    }.to raise_error(OmniAgent::Error, /invalid message role/)
  end

  it "preserves the full raw provider response" do
    messages = [ { role: "user", content: "Hello" } ]
    raw_response = {
      "id" => "chatcmpl_123",
      "object" => "chat.completion",
      "usage" => { "prompt_tokens" => 10, "completion_tokens" => 4, "total_tokens" => 14 },
      "choices" => [
        { "message" => { "content" => "Hi there" } }
      ]
    }

    completions = double("completions")
    chat = double("chat", completions: completions)
    client_instance = instance_double(OpenAI::Client, chat: chat)
    allow(OpenAI::Client).to receive(:new)
      .with(api_key: "token")
      .and_return(client_instance)
    expect(completions).to receive(:create)
      .with(model: "gpt-test", messages: messages)
      .and_return(raw_response)

    result = described_class.new(api_key: "token", model: "gpt-test").chat(messages: messages)

    expect(result.raw_response).to eq(raw_response)
    expect(result.raw_request).to eq(model: "gpt-test", messages: messages)
    expect(result.raw_response["usage"]).to eq({ "prompt_tokens" => 10, "completion_tokens" => 4, "total_tokens" => 14 })
  end

  describe "streaming" do
    it "yields text delta events and returns the final parsed response" do
      messages = [ { role: "user", content: "Hello" } ]

      delta_events = [
        OpenAI::Helpers::Streaming::ChatContentDeltaEvent.new(delta: "Hi", snapshot: "Hi"),
        OpenAI::Helpers::Streaming::ChatContentDeltaEvent.new(delta: " there", snapshot: "Hi there")
      ]
      final_completion = { "choices" => [ { "message" => { "content" => "Hi there" } } ] }

      chat_stream = instance_double(OpenAI::Helpers::Streaming::ChatCompletionStream)
      allow(chat_stream).to receive(:each) { |&block| delta_events.each(&block) }
      allow(chat_stream).to receive(:get_final_completion).and_return(final_completion)

      completions = double("completions")
      chat = double("chat", completions: completions)
      client_instance = instance_double(OpenAI::Client, chat: chat)
      allow(OpenAI::Client).to receive(:new)
        .with(api_key: "token")
        .and_return(client_instance)
      expect(completions).to receive(:stream)
        .with(model: "gpt-test", messages: messages, stream_options: { include_usage: true })
        .and_return(chat_stream)

      events = []
      result = described_class.new(api_key: "token", model: "gpt-test")
        .chat(messages: messages, stream: ->(event) { events << event })

      expect(events.map(&:text)).to eq([ "Hi", " there" ])
      expect(events).to all(satisfy(&:text?))
      expect(result.content).to eq("Hi there")
    end

    it "ignores non-content-delta events, such as tool call argument deltas" do
      messages = [ { role: "user", content: "Weather?" } ]

      stream_events = [
        OpenAI::Helpers::Streaming::ChatFunctionToolCallArgumentsDeltaEvent.new(
          name: "GetWeather", index: 0, arguments_delta: "{\"city", arguments: "{\"city", parsed: nil
        ),
        OpenAI::Helpers::Streaming::ChatContentDeltaEvent.new(delta: "Hi", snapshot: "Hi")
      ]
      final_completion = {
        "choices" => [
          { "message" => { "content" => nil, "tool_calls" => [ { "id" => "call_1", "function" => { "name" => "GetWeather", "arguments" => "{\"city\":\"Paris\"}" } } ] } }
        ]
      }

      chat_stream = instance_double(OpenAI::Helpers::Streaming::ChatCompletionStream)
      allow(chat_stream).to receive(:each) { |&block| stream_events.each(&block) }
      allow(chat_stream).to receive(:get_final_completion).and_return(final_completion)

      completions = double("completions")
      chat = double("chat", completions: completions)
      client_instance = instance_double(OpenAI::Client, chat: chat)
      allow(OpenAI::Client).to receive(:new)
        .with(api_key: "token")
        .and_return(client_instance)
      allow(completions).to receive(:stream).and_return(chat_stream)

      events = []
      result = described_class.new(api_key: "token", model: "gpt-test")
        .chat(messages: messages, stream: ->(event) { events << event })

      expect(events.map(&:text)).to eq([ "Hi" ])
      expect(result.tool_calls).to eq([ { id: "call_1", name: "GetWeather", arguments: { "city" => "Paris" } } ])
    end
  end

  # Through the real openai gem, so a change in its response objects shows up here.
  describe "token usage" do
    let(:url) { "https://api.openai.com/v1/chat/completions" }
    let(:messages) { [ { role: "user", content: "Hello" } ] }
    let(:usage) { { prompt_tokens: 12, completion_tokens: 3, total_tokens: 15 } }
    let(:provider) { described_class.new(api_key: "token", model: "gpt-test") }

    def completion(**fields)
      { id: "c1", object: "chat.completion", created: 1, model: "gpt-test" }.merge(fields)
    end

    it "reports the tokens of a completion" do
      body = completion(usage: usage, choices: [ { index: 0, finish_reason: "stop", message: { role: "assistant", content: "Hi" } } ])
      WebMock.stub_request(:post, url).to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: body.to_json)

      expect(provider.chat(messages: messages).usage).to eq(input_tokens: 12, output_tokens: 3, total_tokens: 15)
    end

    it "reports the tokens of a streamed completion, which OpenAI only sends when asked" do
      chunks = [
        completion(object: "chat.completion.chunk", choices: [ { index: 0, delta: { role: "assistant", content: "Hi" }, finish_reason: nil } ]),
        completion(object: "chat.completion.chunk", choices: [ { index: 0, delta: {}, finish_reason: "stop" } ]),
        completion(object: "chat.completion.chunk", choices: [], usage: usage)
      ]
      request = WebMock.stub_request(:post, url)
        .with(body: hash_including(stream_options: { include_usage: true }))
        .to_return(status: 200, headers: { "Content-Type" => "text/event-stream" },
                   body: chunks.map { |chunk| "data: #{chunk.to_json}\n\n" }.join + "data: [DONE]\n\n")

      events = []
      result = provider.chat(messages: messages, stream: ->(event) { events << event })

      expect(request).to have_been_requested
      expect(events.map(&:text)).to eq([ "Hi" ])
      expect(result.usage).to eq(input_tokens: 12, output_tokens: 3, total_tokens: 15)
    end

    it "is nil when the server leaves usage out" do
      body = completion(choices: [ { index: 0, finish_reason: "stop", message: { role: "assistant", content: "Hi" } } ])
      WebMock.stub_request(:post, url).to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: body.to_json)

      expect(provider.chat(messages: messages).usage).to be_nil
    end
  end

  describe "retry behavior" do
    before { allow_any_instance_of(described_class).to receive(:sleep) }

    it "retries on rate limit errors and succeeds" do
      messages = [ { role: "user", content: "Hello" } ]
      completions = double("completions")
      chat = double("chat", completions: completions)
      client_instance = instance_double(OpenAI::Client, chat: chat)
      allow(OpenAI::Client).to receive(:new).and_return(client_instance)

      rate_limit_error = OpenAI::Errors::RateLimitError.new(
        url: URI("https://api.openai.com"), status: 429, headers: {}, body: nil, request: nil, response: nil, message: "rate limited"
      )

      call_count = 0
      allow(completions).to receive(:create) do
        call_count += 1
        raise rate_limit_error if call_count < 3

        { "choices" => [ { "message" => { "content" => "Hi" } } ] }
      end

      result = described_class.new(api_key: "token", model: "gpt-test").chat(messages: messages)

      expect(call_count).to eq(3)
      expect(result.content).to eq("Hi")
    end

    it "gives up after max_retries and raises OmniAgent::Error" do
      OmniAgent.configuration.max_retries = 2
      messages = [ { role: "user", content: "Hello" } ]
      completions = double("completions")
      chat = double("chat", completions: completions)
      client_instance = instance_double(OpenAI::Client, chat: chat)
      allow(OpenAI::Client).to receive(:new).and_return(client_instance)

      rate_limit_error = OpenAI::Errors::RateLimitError.new(
        url: URI("https://api.openai.com"), status: 429, headers: {}, body: nil, request: nil, response: nil, message: "rate limited"
      )
      allow(completions).to receive(:create).and_raise(rate_limit_error)

      expect {
        described_class.new(api_key: "token", model: "gpt-test").chat(messages: messages)
      }.to raise_error(OmniAgent::Error, /rate limited/)

      expect(completions).to have_received(:create).exactly(3).times
    ensure
      OmniAgent.configuration.max_retries = 3
    end

    it "does not retry on non-retryable errors" do
      messages = [ { role: "user", content: "Hello" } ]
      completions = double("completions")
      chat = double("chat", completions: completions)
      client_instance = instance_double(OpenAI::Client, chat: chat)
      allow(OpenAI::Client).to receive(:new).and_return(client_instance)

      bad_request_error = OpenAI::Errors::BadRequestError.new(
        url: URI("https://api.openai.com"), status: 400, headers: {}, body: nil, request: nil, response: nil, message: "bad request"
      )
      allow(completions).to receive(:create).and_raise(bad_request_error)

      expect {
        described_class.new(api_key: "token", model: "gpt-test").chat(messages: messages)
      }.to raise_error(OmniAgent::Error, /bad request/)

      expect(completions).to have_received(:create).once
    end
  end

  describe "integration tests" do
    before do
      stub_const("OpenAISpecAgent", Module.new)
      stub_const("OpenAISpecAgent::Tools", Module.new)

      web_search_class = Class.new(OmniAgent::Tool) do
        description "Searches the web for current events, news, or factual data."

        metadata category: :research, requires_auth: false

        input do
          string :query, description: "The precise search query to execute"
          integer :limit, description: "Maximum number of results to return", required: false
          boolean :safe_search, description: "Whether to filter explicit content", required: false
        end

        def execute(query:, limit: 5, safe_search: true)
          puts "Searching for #{query} (limit: #{limit}, safe: #{safe_search})..."
          "Found 3 articles about #{query}..."
        end
      end

      stub_const("OpenAISpecAgent::Tools::WebSearch", web_search_class)
    end

    it "formats tools correctly in the payload" do
      provider = described_class.new(api_key: "token", model: "gpt-test")

      completions = double("completions")
      chat = double("chat", completions: completions)
      expect(provider).to receive(:client).and_return(double(chat: chat))
      expect(provider).to receive(:format_tool).with(OpenAISpecAgent::Tools::WebSearch).and_call_original
      expect(completions).to receive(:create).with(
        model: "gpt-test",
        messages: [ { role: "user", content: "Search the web" } ],
        tools: [
          {
            type: "function",
            function: {
              name: "WebSearch",
              description: "Searches the web for current events, news, or factual data.",
              parameters: {
                type: "object",
                properties: {
                  query: { type: "string", description: "The precise search query to execute" },
                  limit: { type: "integer", description: "Maximum number of results to return" },
                  safe_search: { type: "boolean", description: "Whether to filter explicit content" }
                },
                required: [ "query" ],
                additionalProperties: false
              }
            }
          }
        ]
      ).and_return({})

      provider.chat(messages: [ { role: "user", content: "Search the web" } ], tools: [ OpenAISpecAgent::Tools::WebSearch ])
    end
  end
end
