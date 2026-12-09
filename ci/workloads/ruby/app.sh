# Runs in the ruby alpine image: installs sinatra (pure Ruby gems, no compiler) and runs a tiny app; YJIT comes from the env.
gem install --no-document sinatra rackup webrick || exit 1
cat > /tmp/app.rb <<'RB'
require 'sinatra'
set :server, 'webrick'
set :bind, '0.0.0.0'
set :port, 4567
get '/' do
  s = 0
  1.upto(3_000_000) { |i| s = (s + i * 7) % 1000003 }
  yjit = defined?(RubyVM::YJIT) ? RubyVM::YJIT.enabled? : 'n/a'
  "RUBY sum=#{s} yjit=#{yjit} version=#{RUBY_VERSION}\n"
end
RB
exec ruby /tmp/app.rb
