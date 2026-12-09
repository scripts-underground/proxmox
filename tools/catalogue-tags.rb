require 'yaml'

# One vocabulary shared by the catalogue producer, Jekyll, and the tag audit.
class CatalogueTags
  TAG = /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/
  LEGACY_TAG = /\A[A-Za-z0-9][A-Za-z0-9_;-]*\z/

  attr_reader :aliases

  def self.load(root)
    new(YAML.safe_load_file(File.join(root, '_data', 'tags.yml')))
  end

  def initialize(data)
    names = data.fetch('canonical')
    unless names.is_a?(Array) && names.uniq == names && names.all? { |tag| tag.is_a?(String) && TAG.match?(tag) }
      raise ArgumentError, 'Tag registry: expected unique lowercase canonical tags'
    end
    @canonical = names.to_h { |tag| [tag, true] }
    @aliases = data.fetch('aliases')
    unless aliases.is_a?(Hash) && aliases.all? { |old, targets| valid_alias?(old, targets) }
      raise ArgumentError, 'Tag registry: aliases must point directly to canonical tags'
    end
  end

  def normalize(tags, path)
    unless tags.is_a?(Array) && tags.all? { |tag| @canonical.key?(tag) || aliases.key?(tag) }
      raise ArgumentError, "#{path}: unregistered catalogue tags #{tags.inspect}; see _data/tags.yml"
    end
    tags.flat_map { |tag| Array(aliases.fetch(tag, tag)) }.uniq
  end

  def validate_source(tags, metadata_path, script_path: nil)
    canonical = normalize(tags, metadata_path)
    unless tags == canonical
      raise ArgumentError, "#{metadata_path}: expected canonical tags #{canonical.inspect}, got #{tags.inspect}"
    end
    return tags unless script_path

    declarations = File.readlines(script_path, encoding: 'UTF-8').grep(/^\s*var_tags\+?=/)
    default = declarations.first&.match(/\Avar_tags="\$\{var_tags:-([^}]*)\}"\s*\z/)
    unless declarations.one? && default
      raise ArgumentError, "#{script_path}: expected one literal var_tags default"
    end
    script_tags = default[1].split(';', -1)
    unless script_tags == tags
      raise ArgumentError, "#{script_path}: var_tags #{script_tags.inspect} must match #{metadata_path} tags #{tags.inspect}"
    end
    tags
  end

  private

  def valid_alias?(old, targets)
    tags = Array(targets)
    old.is_a?(String) && LEGACY_TAG.match?(old) && !@canonical.key?(old) &&
      !tags.empty? && tags.uniq == tags && tags.all? { |tag| @canonical.key?(tag) }
  end
end
