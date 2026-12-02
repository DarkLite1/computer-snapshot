# 📸 Computer Snapshot

**Set up a Windows computer once, then repeat it on every other computer with one click.**

Computer Snapshot is a portable PowerShell tool that you can run from a USB stick. It saves the settings of a computer in one readable JSON file, called a **configuration**. Restore that file on another computer and you get the same accounts, shares, firewall rules, software and more. No installation needed.

```text
 🖥️ Computer A  ──Export──▶  📄 Configurations\Kiosk.json  ──Restore──▶  🖥️ Computer B, C, D…
```

---

## ✨ What can it set up?

Each part of a configuration is called a **section**. A restore runs the sections in the order below. Click a section for an example and more explanation.

| Section | What it does | Export captures it? |
| ------- | ------------ | :-----------------: |
| [`StartCustomScriptsBefore`](Shared/Examples/StartCustomScriptsBefore.json) | Run your own PowerShell scripts before everything else | ✏️ |
| [`RegionalSettings`](Shared/Examples/RegionalSettings.json) | Language, keyboards, culture, home location and time zone | ✅ |
| [`AccountPolicy`](Shared/Examples/AccountPolicy.md) | Local password rules and account lockout | ✅ |
| [`UserAccounts`](Shared/Examples/UserAccounts.md) | Local user accounts to create, update or remove | ✅ |
| [`UserGroups`](Shared/Examples/UserGroups.json) | Local groups and their members | ✅ |
| [`FirewallRules`](Shared/Examples/FirewallRules.json) | Windows Firewall rules | ✅ |
| [`EnvironmentVariables`](Shared/Examples/EnvironmentVariables.md) | Variables such as `JAVA_HOME`, and entries in `Path` | ✅ |
| [`CreateFolders`](Shared/Examples/CreateFolders.json) | Folders to create | ✏️ |
| [`SmbShares`](Shared/Examples/SmbShares.md) | Shared folders, with share and NTFS permissions | ✅ |
| [`NetworkCards`](Shared/Examples/NetworkCards.md) | Adapter name, IPv4 and IPv6 settings, DNS and more | ✅ |
| [`HostsFileEntries`](Shared/Examples/HostsFileEntries.md) | Host names in the Windows hosts file | ✅ |
| [`NtpTimeServers`](Shared/Examples/NtpTimeServers.json) | Domain time sync or NTP time servers | ✅ |
| [`PowerSettings`](Shared/Examples/PowerSettings.md) | Power plan, sleep and display timeouts, hibernation | ✅ |
| [`RegistryKeys`](Shared/Examples/RegistryKeys.md) | Registry keys and values to set or remove | ✏️ |
| [`ScheduledTasks`](Shared/Examples/ScheduledTasks.md) | Scheduled tasks and whether they are enabled | ✅ |
| [`CopyFilesFolders`](Shared/Examples/CopyFilesFolders.json) | Files and folders to copy from the USB stick | ✏️ |
| [`Software`](Shared/Examples/Software.md) | Applications to install or remove | ✏️ |
| [`Services`](Shared/Examples/Services.md) | Startup type of Windows services, start or stop them | ✏️ |
| [`StartCustomScriptsAfter`](Shared/Examples/StartCustomScriptsAfter.md) | Run your own PowerShell scripts after everything else | ✏️ |

✅ **Captured:** an export reads the current settings from the computer.
✏️ **You fill it in:** Windows can't tell which files, registry values or installers you chose on purpose. An export saves these sections **empty**, ready for you to fill in. Copy what you need from [`Shared/Examples`](Shared/Examples). On restore, an empty section is skipped.

---

## 🚀 Quick Start

1. **Download** the zip file.
2. **Right-click** the zip file, choose **Properties**, tick **Unblock** and click **OK**.
3. Right-click the zip file again and choose **Extract All**. Don't run the wizard from inside the zip. Copy the extracted folder to a USB stick or a local folder if you like.
4. Double-click **`Start wizard.cmd`**. The shortcut `Start wizard.lnk` does the same, but it depends on the folder Windows starts it in and can fail on some computers.
5. Choose a tab: **Restore** or **Export**.

> ⚠️ **Wizard doesn't open?** A message box shows the error. The usual cause is a zip that isn't unblocked or isn't extracted. Repeat steps 2 and 3, and start again.

**Requirements:** Windows with Windows PowerShell 5.1, which every Windows 10 and 11 has. Almost every section changes system settings, so it needs **administrator rights**. When the wizard doesn't run as administrator, it shows a **Restart as administrator** button at the top.

### 📤 Export: save this computer

1. Enter a **configuration name**, such as `Kiosk PC app X`. The default is the computer name with the date and time.
2. Tick the sections you want.
3. For `ScheduledTasks`, enter the Task Scheduler folders to export, separated by commas. The default is `\HC\`. The folder `\` exports every task on the computer, including those of Windows itself; the wizard asks you to confirm that.
4. Tick **Run as administrator** unless the wizard already runs as administrator. Without it, `AccountPolicy` fails and other sections can report missing rights. Tick **Open report** to see the report when done.
5. Click **Export**.

The result is saved as `Configurations\<name>.json`. The wizard never overwrites a file: when the name exists, choose another name or delete the old file first. A report is saved in the `Log` folder and opens in your browser when **Open report** is ticked.

When a section fails, the other sections are still exported. The failed section is saved empty, and the report says why. Only when every section fails is no file written.

> 💡 Open the file in an editor such as VS Code. Remove everything you don't need and fill in the ✏️ sections. **Less is more:** a small configuration is faster and won't change things by accident.

> ⚠️ An export writes `"RunElevated": false` in `Settings`. Set it to `true` before you restore the file, see [A configuration file](#-a-configuration-file). An export also reads **every** local account, firewall rule and network adapter, so remove virtual adapters, built-in accounts and rules you don't want to copy. Each exported account asks for its password on restore.

### 📥 Restore: set up a computer

The wizard guides you step by step:

1. **Configuration:** choose a file from `Configurations` (subfolders are listed too). Click the refresh button after you add a file.
2. **Sections:** untick the sections you want to skip. Sections that are empty in the configuration are grayed out and can't be selected. Here you can also choose to restart afterwards (with a countdown), to open the report, or to restore **Unattended** (see below).
3. **Answer file:** optionally pick saved answers from `Answers` (see [placeholders](#-restore-time-input-placeholders)), or type a name and click **Create** to make a new one. This step is skipped when the selected sections ask nothing.
4. **Questions:** answer what the configuration asks, such as a password or an IP address. Answers from the file are filled in and can be changed for this restore only. Under `Software` you can untick an installer to leave it out; its questions are then not asked. This step is skipped when there is nothing to ask or choose.
5. **Review:** check your choices and start the **Restore**.

**Unattended** takes every answer from the answer file and asks nothing, so every question needs an answer in the file; files that miss some are grayed out. It needs a wizard that runs as administrator, never opens the report, and restores every installer.

Nothing changes on the computer before you click the final button. The configuration is checked first, and when it has problems, nothing is changed. The restore runs in its own window, and the wizard returns to step 1. Afterwards a report shows what was done and what failed. Each section keeps going when one entry fails, and an empty section is skipped.

> 🎯 New here? Try `Configurations\Examples\Prompted Setup.json`. It is a small example that asks three questions.

---

## 📂 Folder Layout

| Folder | What goes in it |
| ------ | --------------- |
| `Configurations\` | Your configurations. Ready-made examples are in `Configurations\Examples\`. |
| `Shared\` | Section files that several configurations reuse (see [Reusing sections](#-reusing-sections)). |
| `Shared\Examples\` | An example of every section, with explanations. |
| `Answers\` | Saved answers to the questions of a configuration (see [Answer files](#-answer-files-skip-the-typing)). |
| `Files\` | Files to copy or scripts to run, used by `CopyFilesFolders` and `StartCustomScripts...`. |
| `Software\` | Installers used by the `Software` section. |
| `Log\` | The HTML report of every export and restore. |
| `Engine\` | The tool itself. You don't need to touch it ([developer docs](Engine/README.MD)). |

Paths in a configuration, such as `Software\\setup.exe`, are relative to this root folder, so the USB stick works from any drive letter. An absolute path, such as `C:\\Tools\\setup.exe`, is used as it is, and environment variables such as `%ProgramData%` are expanded.

---

## 📄 A Configuration File

```json
{
  "$schema": "../Engine/Schemas/config.schema.json",
  "SchemaVersion": 3,
  "Description": "Office PC: Belgian settings and the office printer",
  "Settings": {
    "RebootComputer": false,
    "RestartDelaySeconds": 60,
    "OpenReportInBrowser": true,
    "RunElevated": true
  },
  "Items": {
    "RegionalSettings": {
      "WinSystemLocaleName": "nl-BE",
      "TimeZoneId": "Romance Standard Time",
      "WinHomeLocationGeoId": 21,
      "CultureName": "nl-BE"
    },
    "HostsFileEntries": [
      { "IPAddress": "192.0.2.50", "Hostnames": ["printserver"] }
    ]
  }
}
```

| Setting | Default | Meaning |
| ------- | :-----: | ------- |
| `Description` | none | Shown in the wizard, so you know which configuration to pick. |
| `RebootComputer` | `false` | Restart after a restore, **only** when nothing failed. Cancel the countdown with `shutdown /a`. |
| `RestartDelaySeconds` | `60` | The restart countdown, 0 to 600 seconds. |
| `OpenReportInBrowser` | `true` | Open the report when done. |
| `RunElevated` | `false` | Run as administrator; Windows asks for permission (UAC). Most sections need this, so set it to `true`. |

`Settings` is optional, and so is every setting in it. The wizard shows these settings as the starting choices of a restore, and you can change them for one run. `AccountPolicy` always needs administrator rights and fails without them, whatever `RunElevated` says.

⚠️ **Names are case-sensitive.** Section and setting names must be written exactly as in this README. An unknown name, such as a typo, stops the restore before anything changes, and the report names it.

✍️ **Editor hints:** with the `$schema` line, VS Code completes section names and explains every setting while you type.
💬 **Notes:** add a `"Comment"` to any section or entry to explain it. The tool ignores comments.

---

## 💬 Restore-Time Input (Placeholders)

Some values differ per computer, such as an IP address or a password. Don't hard-code them, and never store a password in a file you share. Use a **placeholder** instead. The restore asks for the value and fills it in.

### How it looks

Write `{{type:question}}` where the value should go:

```json
"UserAccounts": [
  {
    "Name": "{{input:Name of the local account}}",
    "Password": "{{password:Password for this account}}"
  }
]
```

On restore, the wizard shows:

```text
  Name of the local account     [ kiosk            ]
  Password for this account     [ ●●●●●●●●         ]
```

The text after the colon is the question you see, so write it the way you would ask a colleague.

### The seven types

| Placeholder | Asks for | Example answer |
| ----------- | -------- | -------------- |
| `{{input:...}}` | Any text | `kiosk-gent` |
| `{{password:...}}` | A password, hidden while typing | `●●●●●●●●` |
| `{{ipv4address:...}}` | An IPv4 address | `192.168.1.20` |
| `{{ipv4prefix:...}}` | An IPv4 subnet prefix length, 1 to 32 | `24` |
| `{{ipv6address:...}}` | An IPv6 address | `2001:db8::10` |
| `{{ipv6prefix:...}}` | An IPv6 prefix length, 1 to 128 | `64` |
| `{{number:...}}` | A whole number | `30` |

Each answer is checked before anything runs. When a setting allows only certain values, you pick from a list. When it has a range, the allowed range is shown.

### Combine with text

`{{input:...}}`, `{{ipv4address:...}}` and `{{ipv6address:...}}` can sit inside other text. Ask for a short answer once and reuse it in every place you need it:

```json
"Description": "Kiosk account of {{input:Site name}}",
"FolderPaths": ["D:\\Sites\\{{input:Site name}}\\Logs"],
"Hostnames": ["printer-{{input:Site name}}"],
"Arguments": "/S /SERVER={{ipv4address:Print server}}"
```

Answer `gent` and `192.0.2.10` once, and you get `Kiosk account of gent`, `D:\Sites\gent\Logs`, `printer-gent` and `/S /SERVER=192.0.2.10`.

`{{password:...}}`, `{{number:...}}`, `{{ipv4prefix:...}}` and `{{ipv6prefix:...}}` must be the **whole value**, with nothing else between the quotes:

```text
"Password": "{{password:Password for this account}}"  ✅ only the placeholder
"Password": "Pwd-{{password:Last part}}"              ❌ a password with text
"TimeoutMinutes": "{{number:Minutes}}"                ✅ becomes a real number (ex. 30)
"TimeoutMinutes": "{{number:Minutes}}0"               ❌ a number with text
```

A password stays whole, so it is redacted reliably and can't end up in descriptions or paths. A number or prefix stays whole, because the setting needs a real number, not text.

### Good to know

- 🔁 **Asked once, used everywhere:** when the same placeholder appears in several places, you answer it once. The text must match exactly, including capitals.
- 📋 **All questions up front:** every question is asked in one form before the restore starts. Cancel the form and nothing changes on the computer.
- ✔️ **Checked after filling in:** a value with a placeholder inside it is checked once the answers are filled in. When the result isn't valid for that setting, such as a host name with a space, the restore stops before changing anything.
- 🔒 **Passwords stay secret:** they are hidden while typing and replaced by `[redacted]` in the report.
- 🧩 **Shared files too:** placeholders work in section files in `Shared\` (see [Reusing sections](#-reusing-sections)).
- <a id="inside-copied-files"></a>📝 **Inside copied files:** set `"FillPlaceholders": true` on a `CopyFilesFolders` entry. Then the placeholders anywhere in that text file are filled in on the copy ([example](Shared/Examples/CopyFilesFolders.json)). The source must be one existing file with a fixed path, without placeholders in the path. In a file, `{{number:...}}`, `{{ipv4prefix:...}}` and `{{ipv6prefix:...}}` can also sit inside text. `{{password:...}}` isn't allowed, because the password would end up in plain text on the computer.
- 🤖 **Exports use them too:** an export writes static IP addresses, saved task passwords and secret-looking environment variables as placeholders. That way, restoring on several computers never copies one computer's address or password.

### 🗂️ Answer files: skip the typing

Restoring the same configuration on many computers? Save the answers in an **answer file** in the `Answers` folder:

```json
{
  "Comment": "Kiosk in Gent",
  "Answers": {
    "{{input:Name of the local account}}": "kiosk-gent",
    "{{password:Password for this account}}": null
  }
}
```

- Each key is the **placeholder only**, copied exactly from the configuration. For `"Kiosk account of {{input:Site name}}"` the key is `"{{input:Site name}}"`.
- `null` means "ask me during the restore". Leave passwords `null`, so they never sit on the USB stick. A key that no section uses is ignored. A `{{ipv4prefix:...}}`, `{{ipv6prefix:...}}` or `{{number:...}}` answer can be a string (`"24"`) or a number (`24`).
- To create one, open the **Answer file** step in the wizard, type a name and click **Create**. Or run `New answer file.ps1` (see below). Both list every placeholder for you, also those inside copied files. The files that `FillPlaceholders` fills must exist then.
- Make one answer file per site or per computer, for example `Answers\Kiosk\Gent\Prompted Setup.json` ([examples](Answers/Examples)). `Answers\Examples\Dual Stack PC.json` shows the answers for the IPv4 and IPv6 placeholders of `Configurations\Examples\Dual Stack PC.json`.
- **Unattended** (in the wizard or on the command line) asks nothing. Every answer must then be filled in, otherwise the restore stops before changing anything.

> ⚠️ A filled-in password is stored in plain text. Protect the file. Git ignores the `Answers` folder, except `Answers\Examples`.

---

## ♻️ Reusing Sections

Instead of data, a section can point to one file, or a list of files, relative to the root folder. A list is combined in order: lists are joined, and objects are merged property by property. When two files set the same single value differently, the restore stops before changing anything and names both files, so set a value in one file only. A shared file can't point to other files.

```json
"Items": {
  "UserAccounts": "Shared\\UserAccounts Kiosk.json",
  "RegistryKeys": [
    "Shared\\RegistryKeys Common.json",
    "Shared\\RegistryKeys Kiosk.json"
  ]
}
```

Change a shared file once, and every configuration that uses it is updated. See [`Combined Sections.json`](Configurations/Examples/Combined%20Sections.json) and [`Kiosk.json`](Configurations/Examples/Kiosk.json) for working examples.

---

## 🖥️ Command-Line Use

For shortcuts, scripts and deployment tools. Open PowerShell in the root folder.

**Restore** with a picker, then a yes/no question:

```powershell
& '.\Engine\Scripts\Invoke configuration.ps1'
```

**Restore** a specific file without the yes/no question:

```powershell
& '.\Engine\Scripts\Invoke configuration.ps1' `
    -ConfigurationFile 'Configurations\Kiosk.json' `
    -SkipConfirmation
```

**Restore unattended**, with only some sections. Run this from an administrator window. It needs `-ConfigurationFile`, asks nothing (so the answer file must answer every question, otherwise the restore stops before changing anything), and never opens the report or asks for UAC:

```powershell
& '.\Engine\Scripts\Invoke configuration.ps1' `
    -ConfigurationFile 'Configurations\Kiosk.json' `
    -AnswerFile 'Answers\Kiosk\Gent.json' `
    -Items UserAccounts, NetworkCards `
    -Unattended
```

`-Items` takes section names. It only works for sections that are in the configuration, and the run order stays fixed.

**Create an answer file** with every placeholder set to `null`. Add `-Items` to list only the placeholders of some sections, and `-Force` to replace an existing file:

```powershell
& '.\Engine\Scripts\New answer file.ps1' `
    -ConfigurationFile 'Configurations\Kiosk.json' `
    -AnswerFile 'Answers\Kiosk.json'
```

**Export** without the wizard, here with scheduled tasks from two Task Scheduler folders. Run this from an administrator window, because the script doesn't ask for UAC. Without `-Items`, every section is exported, and without `-ExportOptions` the scheduled tasks come from `\HC\`. Add `-Force` to replace an existing configuration:

```powershell
& '.\Engine\Scripts\Invoke scripts.ps1' `
    -Action CreateSnapshot `
    -ConfigurationFile 'Configurations\This PC.json' `
    -Items ScheduledTasks, FirewallRules `
    -ExportOptions @{
      ScheduledTasks = @{ TaskPath = '\HC\', '\Vendor\' }
    }
```

Useful restore options: `-RebootComputer $true`, `-RestartDelaySeconds 30` and `-OpenReportInBrowser $false` override the configuration's settings for one run.

Relative paths, such as `Configurations\Kiosk.json`, are relative to the root folder, wherever you start PowerShell. Reports go to `Log`, named `<computer>-<date>-<time>-<Export or Restore>-<configuration>.html`.

The scripts end with exit code `0` when every section succeeded and `1` when a section failed or the run could not start, so a deployment tool or batch file can check `$LASTEXITCODE` or `%ERRORLEVEL%`.

> 🔗 **One-click restore:** see the shortcuts in `Configurations\Examples`, such as `Restore PC1 Immediately.lnk`. Copy one and change the file name to make your own.

---

## 💡 Tips

- **Start from an example:** `Configurations\Examples` has ready-made setups for a kiosk, office PC, production PC, Remote Desktop, combined sections and prompted questions.
- **Be descriptive:** name configurations clearly (`Kiosk PC for app X`) and fill in `Description`. You'll thank yourself months later.
- **Test first:** restore on a test computer or virtual machine before you roll out.
- **Read the report:** every run writes one to `Log`. It shows what changed and which entries failed.
- **Network changes:** restoring a new IP address on the card you are connected through, for example over Remote Desktop, ends that connection. Restore network settings at the computer itself.
- **Upgrading from an older version?** See [Upgrading](Engine/README.MD#-upgrading-from-an-older-version) and the [version history](Engine/VERSION.MD). Only version 1 configurations can be converted.
