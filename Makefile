.DEFAULT_GOAL := help

.PHONY: help build-site run-site new-post translate-post check-post-names clean preflight lint-markdown lint-markdown-fix

MARKDOWNLINT_CONFIG := $(HOME)/.claude/.markdownlint-cli2.jsonc

# The languages are whatever config/_default/languages.<lang>.toml files exist,
# so adding a language is adding that file -- nothing here lists them. The
# default language lives in the un-suffixed post file, so it is not a valid
# translation suffix.
DEFAULT_LANG := $(shell sed -n 's/^defaultContentLanguage[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' config/_default/hugo.toml)
$(if $(DEFAULT_LANG),,$(error could not read defaultContentLanguage from config/_default/hugo.toml))
TRANSLATION_LANGS := $(filter-out $(DEFAULT_LANG),$(patsubst config/_default/languages.%.toml,%,$(wildcard config/_default/languages.*.toml)))

help: ## Print available targets with one-line descriptions
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

build-site: ## Production build (hugo --gc --minify) into public/
	hugo --gc --minify

# NOTE: run-site deliberately does NOT depend on build-site, unlike the
# usual run-<platform> convention. `hugo server` builds in memory and
# watches for changes; a preceding `hugo --minify` would only produce a
# stale public/ directory that the server ignores.
#
# -D includes drafts, so local preview intentionally differs from what
# deploys: .github/workflows/deploy.yml runs plain `hugo --minify`, so
# drafts stay unpublished on the live site.
#
# --baseURL http://localhost:1313/ overrides config/_default/hugo.toml's
# production baseURL, which is the custom domain https://brosnahan.org/.
# Without this override, `hugo server` inherits that production domain and
# serves everything with links pointed at brosnahan.org instead of
# localhost, so the polling loop and Safari below would be pointed at the
# wrong host. The explicit localhost root pins the local dev server to
# localhost rather than the production domain.
run-site: ## Serve with drafts + live navigation, open in Safari once ready
	@echo "Starting Hugo server (drafts enabled) at http://localhost:1313/ ..."
	@( \
		for i in $$(seq 1 15); do \
			if curl -fs -o /dev/null http://localhost:1313/; then \
				open -a Safari http://localhost:1313/; \
				exit 0; \
			fi; \
			sleep 1; \
		done; \
		echo "Warning: server did not respond after 15 attempts; not opening Safari." >&2 \
	) & \
	hugo server -D --navigateToChanged --baseURL http://localhost:1313/

new-post: ## Create a new post from the archetype (TITLE=<slug> required)
	@if [ -z "$(TITLE)" ]; then \
		echo "Usage: make new-post TITLE=<slug>"; \
		echo "  Example: make new-post TITLE=my-first-post"; \
		exit 1; \
	fi
	@# Posts are filed under content/posts/<YYYY>/YYYY-MM-DD-<slug>.md -- the
	@# year directory is on-disk filing only (no _index.md, so it is not a
	@# Hugo section) and the date is only a filing prefix within it: the
	@# archetype strips both back off into the slug: field, and
	@# config/_default/hugo.toml's [permalinks.page] block strips the year
	@# back out of the URL, so the URL stays /posts/<slug>/. Pass TITLE
	@# without a date. `hugo new` creates the year directory on its own.
	hugo new posts/$$(date +%Y)/$$(date +%F)-$(TITLE).md

# A translation is a sibling file with the same slug: -- the URL keeps the
# English slug, only the language prefix differs (/fr/posts/<slug>/). The
# copy is forced to draft: true so an untranslated body can never publish by
# accident; the translator flips it once the body is done. It fails closed:
# a source without a leading --- frontmatter fence, or a copy that does not
# end up with draft: true inside the frontmatter, is an error (the copy is
# deleted), never a published English body under a translated URL.
#
# The target language is TO, not LANG: LANG is the locale environment
# variable, so it is never empty and would leak into the recipe's shells.
translate-post: ## Scaffold a post translation (POST=<English post path> TO=<code>)
	@if [ -z "$(POST)" ] || [ -z "$(TO)" ]; then \
		echo "Usage: make translate-post POST=<path-to-English-post> TO=<code>"; \
		echo "  Example: make translate-post POST=content/posts/2025/2025-04-23-ai-2027.md TO=fr"; \
		echo "  Languages: $(TRANSLATION_LANGS)"; \
		exit 1; \
	fi
	@case " $(TRANSLATION_LANGS) " in \
		*" $(TO) "*) ;; \
		*) echo "ERROR: TO=$(TO) is not a configured translation language (one of: $(TRANSLATION_LANGS))" >&2; exit 1 ;; \
	esac
	@src="$(POST)"; src="$${src#./}"; \
	if [ -d "$$src" ]; then src="$${src%/}/index.md"; fi; \
	if [ ! -f "$$src" ]; then echo "ERROR: $$src does not exist" >&2; exit 1; fi; \
	case "$$src" in \
		content/posts/[0-9][0-9][0-9][0-9]/*) ;; \
		*) echo "ERROR: $$src is not under content/posts/<YYYY>/" >&2; exit 1 ;; \
	esac; \
	stem=$$(basename "$${src%.md}"); \
	case "$$stem" in \
		*.*) echo "ERROR: $$src is already a translation; pass the English original" >&2; exit 1 ;; \
	esac; \
	if [ "$$(head -n 1 "$$src")" != "---" ]; then \
		echo "ERROR: $$src does not start with a --- frontmatter fence" >&2; exit 1; \
	fi; \
	dst="$${src%.md}.$(TO).md"; \
	if [ -e "$$dst" ]; then echo "ERROR: $$dst already exists" >&2; exit 1; fi; \
	awk '/^---$$/ && n < 2 { n++; if (n == 2 && !d) print "draft: true"; print; next } \
		n == 1 && /^draft:/ { print "draft: true"; d = 1; next } \
		{ print }' "$$src" > "$$dst"; \
	if ! sed -n '2,/^---$$/p' "$$dst" | grep -qx 'draft: true'; then \
		rm -f "$$dst"; \
		echo "ERROR: could not set draft: true in the copy of $$src (is its frontmatter closed?); nothing written" >&2; exit 1; \
	fi; \
	echo "Created $$dst (draft: true) -- translate title, description and body; keep slug and tags in English."

# Guards the content/posts/<YYYY>/YYYY-MM-DD-<slug> layout. It needs
# guarding because nothing else catches a violation: `hugo new
# posts/<year>/<name>.md` with an undated name or a mismatched year
# produces a perfectly valid post (the archetype only STRIPS a date
# prefix, it cannot add one, and it has no idea which directory it was
# invoked under), new posts are draft: true so a build never renders
# them, and once published the slug: field means the URL is correct
# regardless. Only `make new-post` applies the convention, so this is
# what makes it hold for files created any other way.
#
# _index.md is the section list page, not a post, and is exempt at the
# top level of content/posts/ -- but forbidden inside a year directory:
# an _index.md there promotes that directory to a real Hugo section
# (config/_default/hugo.toml's [permalinks.page] block strips the year
# back out of a post's URL, but that only works because the year
# directory is otherwise just a path segment, not a section). A section
# would generate /posts/<year>/ archive pages and make Congo's list.html
# render .Pages as year links instead of posts -- so this is checked
# explicitly, not left to fall out of the other rules.
#
# Translations sit beside the English original as YYYY-MM-DD-<slug>.<lang>.md
# (flat) or index.<lang>.md (inside a bundle). <lang> must be a language with
# a config/_default/languages.<lang>.toml file. A typo like .fe.md has to fail
# because Hugo does not: it reads "ai-2027.fe" as part of the name, so the
# file builds as an extra *English* post that publishes at the same
# /posts/<slug>/ as the original (verified: the English page count goes up by
# one). Likewise a translation with no English sibling would publish at
# /<lang>/posts/<slug>/ with nothing to link back to. That is also why a dot
# in a post filename is only allowed before a language suffix. _index.<lang>.md
# stays forbidden in year directories for the same reason as _index.md.
check-post-names: ## Verify every post lives at content/posts/<YYYY>/YYYY-MM-DD-<slug>, with no _index.md in a year dir
	@status=0; \
	is_lang() { for l in $(TRANSLATION_LANGS); do [ "$$1" = "$$l" ] && return 0; done; return 1; }; \
	bad_top=$$(find content/posts -mindepth 1 -maxdepth 1 \
		! -name '_index.md' \
		! -name '_index.*.md' \
		! -name '[0-9][0-9][0-9][0-9]' \
		! -name '.*' \
		-print); \
	if [ -n "$$bad_top" ]; then \
		echo "ERROR: content/posts/ may only contain _index.md, _index.<lang>.md and YYYY year directories:" >&2; \
		echo "$$bad_top" | sed 's/^/  /' >&2; \
		status=1; \
	fi; \
	for idx in $$(find content/posts -mindepth 1 -maxdepth 1 -name '_index.*.md' -print); do \
		lang=$$(basename "$$idx" .md); lang=$${lang#_index.}; \
		if ! is_lang "$$lang"; then \
			echo "ERROR: $$idx has unknown language suffix '$$lang' (configured: $(TRANSLATION_LANGS))" >&2; \
			status=1; \
		fi; \
	done; \
	for yeardir in content/posts/[0-9][0-9][0-9][0-9]; do \
		[ -d "$$yeardir" ] || continue; \
		year=$$(basename "$$yeardir"); \
		if [ -e "$$yeardir/_index.md" ]; then \
			echo "ERROR: $$yeardir/_index.md is forbidden -- an _index.md inside a year directory promotes it to a real Hugo section, generating /posts/$$year/ archive pages and making Congo's list.html render year links instead of posts." >&2; \
			status=1; \
		fi; \
		for idx in $$(find "$$yeardir" -mindepth 1 -maxdepth 1 -name '_index.*.md' -print); do \
			echo "ERROR: $$idx is forbidden -- like _index.md, it promotes the year directory to a real Hugo section (in that language)." >&2; \
			status=1; \
		done; \
		for entry in $$(find "$$yeardir" -mindepth 1 -maxdepth 1 ! -name '_index.md' ! -name '_index.*.md' ! -name '.*' -print); do \
			name=$$(basename "$$entry"); \
			case "$$name" in \
				[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-*) \
					entryyear=$${name%%-*}; \
					if [ "$$entryyear" != "$$year" ]; then \
						echo "ERROR: $$entry's date prefix ($$entryyear) does not match its year directory ($$year)" >&2; \
						status=1; \
					fi ;; \
				*) \
					echo "ERROR: $$entry does not match YYYY-MM-DD-<slug>" >&2; \
					status=1 ;; \
			esac; \
			if [ -d "$$entry" ]; then \
				case "$$name" in \
					*.*) \
						echo "ERROR: $$entry has a dot in its name; a dot in a post filename is only allowed before a language suffix (<slug>.<lang>.md)" >&2; \
						status=1 ;; \
				esac; \
				for tr in $$(find "$$entry" -mindepth 1 -maxdepth 1 -name 'index.*.md' -print); do \
					lang=$$(basename "$$tr" .md); lang=$${lang#index.}; \
					if ! is_lang "$$lang"; then \
						echo "ERROR: $$tr has unknown language suffix '$$lang' (configured: $(TRANSLATION_LANGS))" >&2; \
						status=1; \
					elif [ ! -f "$$entry/index.md" ]; then \
						echo "ERROR: $$tr is a translation with no English $$entry/index.md" >&2; \
						status=1; \
					fi; \
				done; \
			else \
				case "$$name" in \
					*.*.md) \
						stem=$${name%.md}; lang=$${stem##*.}; base=$${stem%.*}; \
						case "$$base" in \
							*.*) \
								echo "ERROR: $$entry has a dot in its slug; a dot in a post filename is only allowed before a language suffix (<slug>.<lang>.md)" >&2; \
								status=1 ;; \
						esac; \
						if ! is_lang "$$lang"; then \
							echo "ERROR: $$entry has unknown language suffix '$$lang' (configured: $(TRANSLATION_LANGS)); a dot in a post filename is only allowed before a language suffix" >&2; \
							status=1; \
						elif [ ! -f "$$yeardir/$$base.md" ]; then \
							echo "ERROR: $$entry is a translation with no English $$yeardir/$$base.md" >&2; \
							status=1; \
						fi ;; \
				esac; \
			fi; \
		done; \
	done; \
	if [ "$$status" -ne 0 ]; then \
		echo "" >&2; \
		echo "Create posts with: make new-post TITLE=<slug>" >&2; \
		echo "Create translations with: make translate-post POST=<English post path> TO=<lang>" >&2; \
		exit 1; \
	fi
	@echo "Post filenames OK."

clean: ## Remove public/ and resources/_gen
	rm -rf public resources/_gen

lint-markdown: ## Lint every Markdown file — zero warnings required
	markdownlint-cli2 --config $(MARKDOWNLINT_CONFIG) 'content/**/*.md' '!content/ideas/_previous/**' '*.md'

lint-markdown-fix: ## Auto-fix fixable Markdown issues (rewrites files in place)
	markdownlint-cli2 --fix --config $(MARKDOWNLINT_CONFIG) 'content/**/*.md' '!content/ideas/_previous/**' '*.md'

# The steps are chained with && rather than ;. With ; a failing step only
# prints its error and preflight carries on, exiting 0 on the strength of
# whatever ran last -- the gate would report success while a check had
# actually failed. Verified before the fix: check-post-names failing still
# let build-site run and preflight still passed. Keep the && chain.
preflight: ## Pre-merge gate: clean + check-post-names + build-site (skip with SKIP_PREFLIGHT=1)
	@if [ "$(SKIP_PREFLIGHT)" = "1" ]; then \
		echo "SKIP_PREFLIGHT=1 set; skipping preflight."; \
	else \
		$(MAKE) clean && \
		$(MAKE) check-post-names && \
		$(MAKE) build-site && \
		$(MAKE) lint-markdown; \
	fi
