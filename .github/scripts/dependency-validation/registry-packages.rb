# frozen_string_literal: true

require "yaml"

# pnpm 11 and later can put the lockfile for pnpm itself in a document before
# the project's lockfile. safe_load reads only the first document.
def documents(lockfile)
  Psych.parse_stream(lockfile).children.map do |document|
    stream = Psych::Nodes::Stream.new
    stream.children << document
    YAML.safe_load(stream.to_yaml)
  end
end

# Pass only registry package names and exact versions to pnpm store add.
# No PR-provided URLs, scripts, configuration or dependency ranges cross over.
def registry_packages(lockfile)
  packages = documents(lockfile).map { |document| document.is_a?(Hash) ? document.fetch("packages", {}) : nil }
  raise "Ugyldig packages i pnpm-lock.yaml" unless !packages.empty? && packages.all? { |part| part.is_a?(Hash) }
  packages = packages.reduce({}, :merge)

  number = /(?:0|[1-9]\d{0,14})/
  prerelease = /(?:0|[1-9]\d*|\d*[a-zA-Z-][a-zA-Z0-9-]*)/
  build = /[a-zA-Z0-9-]+/
  version = /#{number}\.#{number}\.#{number}(?:-#{prerelease}(?:\.#{prerelease})*)?(?:\+#{build}(?:\.#{build})*)?/
  packages.keys.grep(%r{\A@(navikt|nais)/}).each do |spec|
    unless %r{\A@(navikt|nais)/[a-z0-9][a-z0-9._-]*@#{version}\z}.match?(spec) && spec.bytesize <= 256
      raise "Forventet en fast versjon av en GitHub-pakke i pnpm-lock.yaml"
    end
  end
end

puts registry_packages(STDIN.read) if __FILE__ == $PROGRAM_NAME
