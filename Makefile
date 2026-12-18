# Host-side tasks for number_station. Ruby runs in the dev image.
# make mcp
# make test

IMAGE ?= localhost/number-station-dev:latest
PORT ?= 7777
BIND ?= 0.0.0.0
STATION ?= $(HOME)/number_station
GEM_VOLUME ?= number-station-gems
VERSION := $(shell sed -n 's/^[[:space:]]*VERSION *= *"\([^"]*\)".*/\1/p' lib/number_station/version.rb)
GEM := pkg/number_station-$(VERSION).gem

WORK = -v "$(CURDIR)":/work:z -v "$(GEM_VOLUME)":/usr/local/rvm/gems:z -w /work
STATION_MOUNT = -v "$(STATION)":/station:z -e NUMBER_STATION_HOME=/station

.PHONY: help test build install release clean version validate console image volume bundle shell mcp mcp-stdio service
.DEFAULT_GOAL := help

GEM_CREDENTIALS := $(HOME)/.gem/credentials

help:
	@printf '%s\n' \
		'make image          Build the Fedora dev image ($(IMAGE))' \
		'make volume         Create the gem volume ($(GEM_VOLUME))' \
		'make bundle         bundle install into that volume' \
		'make test           Run test/*_test.rb in the image' \
		'make shell          Interactive shell in the image' \
		'make mcp            Streamable HTTP on 127.0.0.1:$(PORT) (PORT= BIND=)' \
		'make mcp-stdio      MCP on standard input, for one client' \
		'make service         Install the rootless systemd (Quadlet) MCP service (loopback-only)' \
		'make build          Build $(GEM)' \
		'make install        Build the gem and install it into the image' \
		'make release        Tag v$(VERSION), push the tag, and push the gem' \
		'make clean          Remove pkg/ and leftover .gem files' \
		'make version        Print $(VERSION)' \
		'make validate       Validate number_station.gemspec' \
		'make console        IRB with the library loaded'

image:
	podman build -t "$(IMAGE)" -f Containerfile .

volume:
	@podman volume inspect "$(GEM_VOLUME)" >/dev/null 2>&1 || podman volume create "$(GEM_VOLUME)"

bundle: volume
	podman run --rm $(WORK) "$(IMAGE)" bash -lc 'bundle install </dev/null'

test: volume
	podman run --rm $(WORK) "$(IMAGE)" bash -lc 'set -eu; bundle check >/dev/null 2>&1 || bundle install </dev/null; for f in test/*_test.rb; do bundle exec ruby "$$f"; done'

shell: volume
	mkdir -p "$(STATION)"
	podman run --rm -it $(WORK) $(STATION_MOUNT) "$(IMAGE)" bash -l

mcp: volume
	mkdir -p "$(STATION)"
	chmod 700 "$(STATION)"
	podman run --rm -p "127.0.0.1:$(PORT):$(PORT)" $(WORK) $(STATION_MOUNT) "$(IMAGE)" \
		bash -lc 'bundle exec number_station-mcp --host $(BIND) --port $(PORT)'

mcp-stdio: volume
	mkdir -p "$(STATION)"
	chmod 700 "$(STATION)"
	podman run --rm -i $(WORK) $(STATION_MOUNT) "$(IMAGE)" \
		bash -lc 'bundle exec number_station-mcp --stdio'

service: ## Install/update the rootless systemd (Quadlet) service for the MCP server
	@mkdir -p $(HOME)/.config/containers/systemd "$(STATION)"
	@chmod 700 "$(STATION)"
	@podman volume inspect $(GEM_VOLUME) >/dev/null 2>&1 || podman volume create $(GEM_VOLUME)
	@podman image exists $(IMAGE) 2>/dev/null || $(MAKE) image
	install -D -m 644 deploy/number-station.container $(HOME)/.config/containers/systemd/number-station.container
	systemctl --user daemon-reload
	systemctl --user start number-station.service
	@echo "number-station.service installed and started — MCP on http://127.0.0.1:$(PORT)/mcp (loopback only)"

build: clean volume
	podman run --rm $(WORK) "$(IMAGE)" bash -lc 'mkdir -p pkg && gem build number_station.gemspec --output $(GEM)'

install: build
	podman run --rm $(WORK) "$(IMAGE)" bash -lc 'gem install --local $(GEM)'

release: build
	@echo "Tagging v$(VERSION) and pushing the gem to rubygems.org"
	@if [ ! -f "$(GEM_CREDENTIALS)" ] && [ -z "$$GEM_HOST_API_KEY" ]; then \
		echo "RubyGems needs $(GEM_CREDENTIALS) or GEM_HOST_API_KEY"; \
		exit 1; \
	fi
	@if ! git diff --quiet || ! git diff --cached --quiet; then \
		echo "Working tree is dirty. Commit before make release."; \
		exit 1; \
	fi
	@if [ -n "$$(git tag -l v$(VERSION))" ]; then \
		echo "Tag v$(VERSION) already exists."; \
		exit 1; \
	fi
	git tag -a "v$(VERSION)" -m "Version $(VERSION)"
	git push origin "v$(VERSION)"
	@status=0; \
	if [ -f "$(GEM_CREDENTIALS)" ]; then \
		podman run --rm -v "$(GEM_CREDENTIALS)":/root/.gem/credentials:ro,z -e GEM_HOST_API_KEY $(WORK) "$(IMAGE)" bash -lc 'gem push $(GEM)' || status=$$?; \
		restorecon -RF "$(GEM_CREDENTIALS)"; \
	else \
		podman run --rm -e GEM_HOST_API_KEY $(WORK) "$(IMAGE)" bash -lc 'gem push $(GEM)' || status=$$?; \
	fi; \
	exit $$status

clean:
	rm -rf pkg
	rm -f *.gem

version:
	@echo "number_station version: $(VERSION)"

validate: volume
	podman run --rm $(WORK) "$(IMAGE)" bash -lc 'bundle exec ruby -r rubygems -e "spec = Gem::Specification.load(%q{number_station.gemspec}); spec.validate; puts %q{Gemspec is valid}; puts %q{  Name: } + spec.name; puts %q{  Version: } + spec.version.to_s; puts %q{  License: } + spec.license.to_s; puts %q{  Required Ruby: } + spec.required_ruby_version.to_s; puts %q{  Dependencies: } + spec.dependencies.map(&:name).join(%q{, }); puts %q{  Files: } + spec.files.size.to_s"'

console: volume
	podman run --rm -it $(WORK) "$(IMAGE)" bash -lc 'bundle exec irb -r number_station'
