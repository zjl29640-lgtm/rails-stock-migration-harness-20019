FROM ruby:3.3.6-slim-bookworm

ENV RUBYOPT="-W0" \
    BUNDLE_GEMFILE=/app/Gemfile \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_FROZEN=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential libpq-dev python3 python3-pip \
 && rm -rf /var/lib/apt/lists/*

COPY workspace/Gemfile workspace/Gemfile.lock ./
RUN bundle install --jobs 4 --retry 2

COPY requirements.lock ./
RUN python3 -m pip install --break-system-packages --no-cache-dir \
      -r requirements.lock \
 && python3 -B -c "import pg8000.dbapi; import redis; print('python drivers load ok')"

COPY workspace ./workspace
COPY src ./src
COPY fixtures ./fixtures
COPY db ./db
COPY instruction.md README.md LICENSE LICENSING.md task.yaml \
     Dockerfile docker-compose.yml spdx_inventory.json ./

RUN ruby -c workspace/app/boot.rb \
 && ruby -c workspace/bin/server.rb \
 && bundle exec ruby -e "require 'pg'; require 'redis'; require 'puma'; require 'rack'; puts 'drivers load ok'" \
 && python3 -B -c "import pg8000.dbapi; import redis; import src; print('depot ops load ok', src.__version__)" \
 && ruby workspace/db/seeds.rb

EXPOSE 8080
CMD ["bundle", "exec", "ruby", "workspace/bin/server.rb"]
