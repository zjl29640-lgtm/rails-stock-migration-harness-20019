FROM ruby:3.3.6-slim-bookworm

ENV RUBYOPT="-W0"

WORKDIR /workspace

COPY . ./

RUN ruby -c workspace/app/models/depot_store.rb \
 && ruby -c workspace/app/controllers/orders_controller.rb \
 && ruby -c verifier/verify.rb \
 && ruby workspace/db/seeds.rb

CMD ["ruby", "workspace/db/seeds.rb"]
