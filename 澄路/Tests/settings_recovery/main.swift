import Foundation

var checks = 0
func check(_ name: String, _ value: Bool) { guard value else { fatalError(name) }; checks += 1; print("PASS " + name) }
let root = FileManager.default.temporaryDirectory.appendingPathComponent("chenglu-settings-tests-" + UUID().uuidString)
try PrivateFiles.directory(root)
defer { try? FileManager.default.removeItem(at: root) }
func path(_ name: String) -> URL { root.appendingPathComponent(name) }
func store(_ name: String) -> RecoverableSettings<Preferences> { RecoverableSettings(path(name), validate: SettingsValidation.preferences) }
let corrupted = Data("{broken secret-like fixture".utf8)

let fresh = store("new.json")
check("new install defaults remain writable", fresh.load(defaultValue: Preferences()) != nil && fresh.writable)
var custom = Preferences(); custom.appearance = "dark"; custom.menuBarShowsSpeed = false
try fresh.save(custom)
check("primary and recovery copy have same current preferences", try Data(contentsOf: fresh.url) == Data(contentsOf: fresh.backupURL))
check("backup permissions restrict to owner", (try FileManager.default.attributesOfItem(atPath: fresh.backupURL.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
try PrivateFiles.write(corrupted, to: fresh.url)
let repaired = store("new.json")
let recovered = repaired.load(defaultValue: Preferences())
check("corrupt primary restores current backup", recovered?.appearance == "dark" && recovered?.menuBarShowsSpeed == false && repaired.writable)
let damaged = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("new.json.damaged-") }
check("corrupt bytes retained in independent private archive", damaged.count == 1 && (try? Data(contentsOf: damaged[0])) == corrupted)
check("recovered primary decodes after restart", store("new.json").load(defaultValue: Preferences())?.appearance == "dark")

try PrivateFiles.write(corrupted, to: path("defaults.json"))
let defaults = store("defaults.json")
check("preferences without good backup recover default with notice", defaults.load(defaultValue: Preferences())?.appearance == "system" && defaults.writable && defaults.warning != nil)
check("default recovery persists valid primary", try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: defaults.url)).appearance == "system")
var invalid = custom; invalid.controllerPort = invalid.mixedPort
try PrivateFiles.write(JSONEncoder().encode(invalid), to: path("invalid.json"))
check("semantically invalid port configuration uses safe defaults", store("invalid.json").load(defaultValue: Preferences())?.mixedPort == 18790)

let profile = Profile(id: UUID(), name: "fixture", source: "local", updatedAt: Date(), isSubscription: false)
let indexURL = path("profiles.json")
let provider = path(profile.fileName)
try PrivateFiles.write(Data("provider fixture".utf8), to: provider)
try PrivateFiles.write(Data("account fixture".utf8), to: path("account.json"))
try PrivateFiles.write(corrupted, to: indexURL)
let index = RecoverableSettings<[Profile]>(indexURL, validate: SettingsValidation.profiles)
check("damaged index without valid backup never becomes empty writable list", index.load(defaultValue: [], allowDamagedDefault: false) == nil && !index.writable)
do { try index.save([]); check("locked index save must throw", false) } catch { check("locked save preserves damaged index", try Data(contentsOf: indexURL) == corrupted) }
check("recovery leaves node bytes and account bytes untouched", try Data(contentsOf: provider) == Data("provider fixture".utf8) && Data(contentsOf: path("account.json")) == Data("account fixture".utf8))
let missing = RecoverableSettings<[Profile]>(path("missing-index.json"), validate: SettingsValidation.profiles)
check("missing index with existing providers is locked", missing.load(defaultValue: [], allowMissing: false, allowDamagedDefault: false) == nil && !missing.writable)
try PrivateFiles.write(JSONEncoder().encode([profile]), to: index.backupURL)
let indexRecovered = RecoverableSettings<[Profile]>(indexURL, validate: SettingsValidation.profiles)
check("valid profile backup restores original identity", indexRecovered.load(defaultValue: [], allowDamagedDefault: false)?.first?.id == profile.id && indexRecovered.writable)
check("duplicate profile IDs are rejected", !SettingsValidation.profiles([profile, profile]))

let changed = store("external.json"); _ = changed.load(defaultValue: Preferences()); try changed.save(custom)
let external = try JSONEncoder().encode(Preferences())
try PrivateFiles.write(external, to: changed.url)
do { try changed.save(custom); check("external replacement must throw", false) } catch { check("external changes preserved without overwrite", try Data(contentsOf: changed.url) == external && !changed.writable) }

try PrivateFiles.write(external, to: path("symlink-target.json"))
try FileManager.default.createSymbolicLink(at: path("symlink.json"), withDestinationURL: path("symlink-target.json"))
let linked = store("symlink.json")
check("primary symlink is read-only and never followed", linked.load(defaultValue: Preferences()) == nil && !linked.writable && (try? Data(contentsOf: path("symlink-target.json"))) == external)
try PrivateFiles.write(external, to: path("bad-backup.json"))
try FileManager.default.createDirectory(at: path("bad-backup.json.last-good"), withIntermediateDirectories: false)
let badBackup = store("bad-backup.json")
check("unusable backup prevents unsafe primary mutation", badBackup.load(defaultValue: Preferences()) == nil && !badBackup.writable && (try? Data(contentsOf: badBackup.url)) == external)

let second = store("new.json"); _ = second.load(defaultValue: Preferences())
var next = custom; next.appearance = "light"; try second.save(next)
try PrivateFiles.write(corrupted, to: second.url)
check("subsequent recovery uses latest successful preference save", store("new.json").load(defaultValue: Preferences())?.appearance == "light")
print("\(checks) settings recovery checks passed")
