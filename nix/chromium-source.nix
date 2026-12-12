{
  available,
  required,
  revision,
}:
if
  available == "159.0.8154.58"
  && required == "159.0.8154.59"
  && revision == "dddaafb376caed960222ec039fe068737c3bb2db"
then
  # Chromium feb46ee808abee961e9321277b70b55697d3f8ad has exactly one
  # parent (the .58 tag) and changes only chrome/VERSION. DEPS is identical.
  {
    version = required;
    patch = ../patches/chromium-159.0.8154.59.patch;
  }
else
  {
    version = available;
    patch = null;
  }
