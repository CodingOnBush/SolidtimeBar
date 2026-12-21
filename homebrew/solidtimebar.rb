# Modèle du cask Homebrew. Le workflow .github/workflows/release.yml remplace
# __VERSION__ et __SHA256__ puis publie le fichier dans CodingOnBush/homebrew-tap (Casks/solidtimebar.rb).
cask "solidtimebar" do
  version "__VERSION__"
  sha256 "__SHA256__"

  url "https://github.com/CodingOnBush/SolidtimeBar/releases/download/v#{version}/SolidtimeBar.zip"
  name "SolidtimeBar"
  desc "Menu bar app to control your Solidtime timer"
  homepage "https://github.com/CodingOnBush/SolidtimeBar"

  depends_on macos: :sonoma

  app "SolidtimeBar.app"

  # L'app est signée ad hoc, pas notarisée : on retire la quarantaine pour que Gatekeeper ne la bloque pas.
  postflight_steps do
    run "/usr/bin/xattr",
        args:           ["-dr", "com.apple.quarantine", "{{appdir}}/SolidtimeBar.app"],
        writable_paths: ["{{appdir}}/SolidtimeBar.app"]
  end

  uninstall quit: "local.solidtimebar"

  zap trash: "~/Library/Preferences/local.solidtimebar.plist"
end
