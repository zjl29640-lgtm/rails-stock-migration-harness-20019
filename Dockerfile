FROM ruby:3.3.6-slim-bookworm

ENV RUBYOPT="-W0" \
    BUNDLE_GEMFILE=/app/Gemfile \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_FROZEN=1

WORKDIR /app

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential libpq-dev \
 && rm -rf /var/lib/apt/lists/*

COPY workspace/Gemfile workspace/Gemfile.lock ./
RUN bundle install --jobs 4 --retry 2

COPY workspace ./workspace
COPY fixtures ./fixtures
COPY db ./db
COPY instruction.md README.md LICENSE LICENSING.md task.yaml \
     Dockerfile docker-compose.yml spdx_inventory.json ./

RUN ruby -c workspace/app/boot.rb \
 && ruby -c workspace/bin/server.rb \
 && bundle exec ruby -e "require 'pg'; require 'redis'; require 'puma'; require 'rack'; puts 'drivers load ok'" \
 && ruby workspace/db/seeds.rb

EXPOSE 8080
CMD ["bundle", "exec", "ruby", "workspace/bin/server.rb"]
