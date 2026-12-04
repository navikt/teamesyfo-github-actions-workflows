# frozen_string_literal: true

require "yaml"

# Pass only registry package names and exact versions to pnpm store add.
# No PR-provided URLs, scripts, configuration or dependency ranges cross over.
def registry_packages(lockfile)
  packages = YAML.safe_load(lockfile).fetch("packages")
  raise "Ugyldig packages i pnpm-lock.yaml" unless packages.is_a?(Hash)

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
