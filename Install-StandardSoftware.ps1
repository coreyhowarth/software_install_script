# ============================================================
#  Lets you check apps in a shared folder, copy them to your
#  Desktop, and optionally run their installers.
#  Writes a log of each run to S:\Nick's Stuff\Automation\Logs
# ============================================================

# --- Startup checks -----------------------------------------

# Source Repository
$sourcePath = "\\Your\path\to\anywhere"

# --- Logging setup ------------------------------------------
$logFolder = "\\Your\path\to\anywhere"
$logFolder = Join-Path $logFolder (Get-Date -Format "yyyy-MM")
$timestamp = Get-Date -Format "yyyy-MM-dd_hh-mm tt"

try {
    $userLabel = ([adsisearcher]"(samaccountname=$env:USERNAME)").FindOne().Properties.displayname[0]
} catch { }
if (-not $userLabel) { $userLabel = $env:USERNAME }

# Look up the person's display name in Active Directory (falls back to the ID)
try {
    $userLabel = ([adsisearcher]"(samaccountname=$env:USERNAME)").FindOne().Properties.displayname[0]
} catch { }
if (-not $userLabel) { $userLabel = $env:USERNAME }

$logName = "$timestamp - $userLabel - $($env:COMPUTERNAME).log"

try {
    # Create the Logs folder if it doesn't exist yet
    if (-not (Test-Path -LiteralPath $logFolder)) {
        New-Item -ItemType Directory -Path $logFolder -Force -ErrorAction Stop | Out-Null
    }
    $logFile = Join-Path $logFolder $logName
    # Test that we can actually write there
    Add-Content -LiteralPath $logFile -Value "" -ErrorAction Stop
}
catch {
    # Fallback: log locally if the S: drive isn't reachable
    $logFile = Join-Path $env:TEMP $logName
}

# Writes one timestamped line to the log
function Write-Log {
    param([string]$Message, [ValidateSet("INFO","WARN","ERROR")][string]$Level = "INFO")
    $line = "{0} [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Level, $Message
    try { Add-Content -LiteralPath $logFile -Value $line -ErrorAction Stop } catch { }
}

# --- Gather user and network info ---------------------------
# Account the script is actually running as (shows the admin account if elevated)
$runAsUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

# IPv4 addresses, skipping loopback (127.x) and self-assigned (169.254.x) addresses
try {
    $ipAddresses = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' }).IPAddress -join ', '
}
catch {
    # Fallback for systems without the NetTCPIP module
    $ipAddresses = ([System.Net.Dns]::GetHostAddresses($env:COMPUTERNAME) |
        Where-Object { $_.AddressFamily -eq 'InterNetwork' -and $_.IPAddressToString -notlike '127.*' }).IPAddressToString -join ', '
}
if (-not $ipAddresses) { $ipAddresses = "Unknown" }

Write-Log "===== Standard Software Installer started ====="
Write-Log "Username: $env:USERDOMAIN\$env:USERNAME | Running as: $runAsUser"
Write-Log "Computer: $env:COMPUTERNAME | IP address: $ipAddresses"
Write-Log "Source: $sourcePath"
Write-Log "Log file: $logFile"

try {
    # Make sure the source path exists
    $source = Get-Item -LiteralPath $sourcePath -ErrorAction Stop

    # It must be a folder, not a file
    if ($source -isnot [System.IO.DirectoryInfo]) { throw "Source path must be a folder." }

    # Find the current user's Desktop folder
    $desktopPath = [Environment]::GetFolderPath("DesktopDirectory")
    if (-not (Test-Path -LiteralPath $desktopPath)) { throw "Desktop not found." }

    Write-Log "Startup checks passed. Desktop: $desktopPath"
}
catch {
    Write-Log "Startup failed: $($_.Exception.Message)" "ERROR"
    # Show the error in red and wait before closing
    Write-Host $_.Exception.Message -ForegroundColor Red
    Read-Host "Press Enter to exit"
    return
}

# --- Load Windows GUI libraries -----------------------------
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()   # Modern Windows look

$appTitle = "Standard Software Installer"

# --- Main window --------------------------------------------
$form = New-Object System.Windows.Forms.Form
$form.Text = $appTitle
$form.Size = New-Object System.Drawing.Size(700,550)
$form.MinimumSize = New-Object System.Drawing.Size(600,400)   # Prevent shrinking too small
$form.StartPosition = "CenterScreen"

# --- Folder tree with checkboxes ----------------------------
$treeView = New-Object System.Windows.Forms.TreeView
$treeView.Location = New-Object System.Drawing.Point(10,10)
$treeView.Size = New-Object System.Drawing.Size(660,400)
$treeView.HideSelection = $false          # Keep highlight visible when clicking buttons
$treeView.CheckBoxes = $true              # Show a checkbox next to every item
$treeView.Anchor = 'Top,Bottom,Left,Right' # Grow/shrink with the window
$form.Controls.Add($treeView)

# --- Status label (shows selected path + checked count) -----
$pathLabel = New-Object System.Windows.Forms.Label
$pathLabel.Location = New-Object System.Drawing.Point(10,420)
$pathLabel.Size = New-Object System.Drawing.Size(660,20)
$pathLabel.Text = "Checked: 0"
$pathLabel.AutoEllipsis = $true           # Add "..." if text is too long
$pathLabel.Anchor = 'Bottom,Left,Right'
$form.Controls.Add($pathLabel)

# Helper: creates a button along the bottom row
function New-Button($text, $x, $width, $anchor) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.Location = New-Object System.Drawing.Point($x,450)
    $b.Size = New-Object System.Drawing.Size($width,35)
    $b.Anchor = $anchor
    $form.Controls.Add($b)
    return $b
}

# --- Bottom buttons -----------------------------------------
$installButton  = New-Button "Install Checked" 10  130 'Bottom,Left'
$clearButton    = New-Button "Clear Checks"    150 100 'Bottom,Left'
$expandButton   = New-Button "Expand All"      260 100 'Bottom,Left'
$collapseButton = New-Button "Collapse All"    370 100 'Bottom,Left'
$exitButton     = New-Button "Exit"            570 100 'Bottom,Right'
$form.CancelButton = $exitButton          # Esc key = Exit

# --- Helper functions ---------------------------------------

# Loads the contents of ONE folder into the tree (not the whole share, for speed)
function Add-ChildNodes {
    param([System.Windows.Forms.TreeNode]$ParentNode)
    $ParentNode.Nodes.Clear()             # Remove the "Loading..." placeholder
    try {
        # List folders first, then files, alphabetically
        Get-ChildItem -LiteralPath $ParentNode.Tag -Force -ErrorAction Stop |
            Sort-Object @{Expression='PSIsContainer';Descending=$true}, Name |
            ForEach-Object {
                $node = New-Object System.Windows.Forms.TreeNode($_.Name)
                $node.Tag = $_.FullName           # Store the full path on the node
                $node.Checked = $ParentNode.Checked   # If parent is checked, check this too

                # Folders get a fake child so the expand (+) arrow appears
                if ($_.PSIsContainer) { [void]$node.Nodes.Add("Loading...") }

                [void]$ParentNode.Nodes.Add($node)
            }
    }
    catch {
        # Folder couldn't be read (permissions, network, etc.)
        Write-Log "Could not read folder: $($ParentNode.Tag) - $($_.Exception.Message)" "WARN"
        [void]$ParentNode.Nodes.Add("(Access denied)")
    }
}

# Expands only folders already loaded (avoids scanning the entire share)
function Expand-Loaded {
    param($Nodes)
    foreach ($n in $Nodes) {
        $isPlaceholder = $n.Nodes.Count -eq 1 -and $n.Nodes[0].Text -eq "Loading..."
        if ($n.Nodes.Count -gt 0 -and -not $isPlaceholder) {
            $n.Expand()
            Expand-Loaded -Nodes $n.Nodes     # Repeat for sub-folders
        }
    }
}

# Returns the highest-level checked items.
# If a folder is checked, its contents are skipped (the folder copy includes them).
function Get-CheckedNodes {
    param($Nodes)
    foreach ($n in $Nodes) {
        if ($n.Checked -and $n.Tag) { $n }
        elseif ($n.Nodes.Count -gt 0) { Get-CheckedNodes -Nodes $n.Nodes }
    }
}

# Checks or unchecks every item under a node
function Set-ChildChecks {
    param($Nodes, [bool]$State)
    foreach ($n in $Nodes) {
        $n.Checked = $State
        if ($n.Nodes.Count -gt 0) { Set-ChildChecks -Nodes $n.Nodes -State $State }
    }
}

# Refreshes the "Checked: X" counter
function Update-CheckCount {
    $count = @(Get-CheckedNodes -Nodes $treeView.Nodes).Count
    $pathLabel.Text = "Checked: $count"
}

# --- Tree events --------------------------------------------

# When a folder is expanded for the first time, load its contents
$treeView.Add_BeforeExpand({
    param($s, $e)
    if ($e.Node.Nodes.Count -eq 1 -and $e.Node.Nodes[0].Text -eq "Loading...") {
        $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor   # Busy cursor
        $treeView.BeginUpdate()                                      # Pause redraw (faster)
        Add-ChildNodes -ParentNode $e.Node
        $treeView.EndUpdate()
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
    }
})

# When the user checks/unchecks a box
$treeView.Add_AfterCheck({
    param($s, $e)
    # Ignore changes made by the script itself (prevents an endless loop)
    if ($e.Action -eq [System.Windows.Forms.TreeViewAction]::Unknown) { return }

    # Placeholder rows ("Loading...", "Access denied") can't be checked
    if (-not $e.Node.Tag) { $e.Node.Checked = $false; return }

    # Apply the same check state to everything inside a folder
    $treeView.BeginUpdate()
    Set-ChildChecks -Nodes $e.Node.Nodes -State $e.Node.Checked
    $treeView.EndUpdate()
    Update-CheckCount
})

# When an item is highlighted, show its full path
$treeView.Add_AfterSelect({
    $p = $treeView.SelectedNode.Tag
    if ($p) { $pathLabel.Text = "Selected: $p   |   Checked: $(@(Get-CheckedNodes -Nodes $treeView.Nodes).Count)" }
})

# --- Build the starting tree --------------------------------
$rootNode = New-Object System.Windows.Forms.TreeNode($source.Name)
$rootNode.Tag = $source.FullName
[void]$treeView.Nodes.Add($rootNode)
Add-ChildNodes -ParentNode $rootNode      # Load the top level
$rootNode.Expand()

# --- Button actions -----------------------------------------

# Expand All: opens every folder that's already been loaded
$expandButton.Add_Click({
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    $treeView.BeginUpdate()
    Expand-Loaded -Nodes $treeView.Nodes
    $treeView.EndUpdate()
    $form.Cursor = [System.Windows.Forms.Cursors]::Default
})

# Collapse All: closes everything except the top folder
$collapseButton.Add_Click({
    $treeView.CollapseAll()
    $rootNode.Expand()
})

# Clear Checks: unchecks everything
$clearButton.Add_Click({
    $treeView.BeginUpdate()
    Set-ChildChecks -Nodes $treeView.Nodes -State $false
    $treeView.EndUpdate()
    Update-CheckCount
})

# Exit: closes the window
$exitButton.Add_Click({ $form.Close() })

# --- Install Checked: copy items, then optionally run installers
$installButton.Add_Click({
    # Get everything the user checked
    $checked = @(Get-CheckedNodes -Nodes $treeView.Nodes)
    if ($checked.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please check at least one app.")
        return
    }

    Write-Log "Install clicked. $($checked.Count) item(s) checked: $(($checked | ForEach-Object Text) -join ', ')"

    # Lists to track results for the summary
    $copied = @(); $skipped = @(); $failed = @(); $installers = @()
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor

    # --- Step 1: Copy each checked item to the Desktop ---
    $i = 0
    foreach ($node in $checked) {
        $i++
        try {
            $item = Get-Item -LiteralPath $node.Tag -ErrorAction Stop
            $destination = Join-Path $desktopPath $item.Name

            # Show progress in the title bar
            $form.Text = "Copying $i of $($checked.Count): $($item.Name)..."
            $form.Refresh()

            if (Test-Path -LiteralPath $destination) {
                # Already on Desktop - don't overwrite
                $skipped += $item.Name
                Write-Log "SKIPPED (already on Desktop): $($item.FullName)" "WARN"
            }
            else {
                # Copy the file or whole folder
                Copy-Item -LiteralPath $item.FullName -Destination $destination -Recurse -ErrorAction Stop
                $copied += $item.Name
                Write-Log "COPIED: $($item.FullName) -> $destination"
            }

            # Remember installer files (.exe/.msi/.bat) to run later
            if (-not $item.PSIsContainer -and $item.Extension -match '^\.(exe|msi|bat)$') {
                $installers += [pscustomobject]@{ Name = $item.Name; Path = $destination; Ext = $item.Extension.ToLower() }
            }
        }
        catch {
            # Record the failure and keep going with the rest
            $failed += "$($node.Text): $($_.Exception.Message)"
            Write-Log "COPY FAILED: $($node.Tag) - $($_.Exception.Message)" "ERROR"
        }
    }

    # Reset cursor and title after copying
    $form.Cursor = [System.Windows.Forms.Cursors]::Default
    $form.Text = $appTitle

    Write-Log "Copy summary: $($copied.Count) copied, $($skipped.Count) skipped, $($failed.Count) failed."

    # --- Step 2: Build the summary message ---
    $msg = ""
    if ($copied)  { $msg += "Copied:`n  " + ($copied -join "`n  ") + "`n`n" }
    if ($skipped) { $msg += "Already on Desktop (skipped):`n  " + ($skipped -join "`n  ") + "`n`n" }
    if ($failed)  { $msg += "Failed:`n  " + ($failed -join "`n  ") + "`n`n" }

    # --- Step 3: Offer to run installers ---
    if ($installers.Count -gt 0) {
        $msg += "Run these installers now (one at a time)?`n  " + (($installers | ForEach-Object Name) -join "`n  ")
        $ans = [System.Windows.Forms.MessageBox]::Show($msg, "Install", 'YesNo', 'Question')
        Write-Log "User chose '$ans' to run $($installers.Count) installer(s)."

        if ($ans -eq 'Yes') {
            $n = 0
            foreach ($inst in $installers) {
                $n++
                $form.Text = "Installing $n of $($installers.Count): $($inst.Name)..."
                $form.Refresh()
                try {
                    Write-Log "INSTALL START: $($inst.Path)"
                    # -Wait makes each installer finish before the next starts
                    # -PassThru lets us read the exit code
                    $proc = switch ($inst.Ext) {
                        ".exe" { Start-Process -FilePath $inst.Path -WorkingDirectory $desktopPath -Wait -PassThru }
                        ".msi" { Start-Process -FilePath "msiexec.exe" -ArgumentList "/i `"$($inst.Path)`"" -Wait -PassThru }
                        ".bat" { Start-Process -FilePath $env:ComSpec -ArgumentList "/c `"$($inst.Path)`"" -Wait -PassThru }
                    }
                    $code = $proc.ExitCode
                    # 0 = success, 3010 = success but reboot required (MSI)
                    $lvl = if ($code -in 0,3010) { "INFO" } else { "WARN" }
                    Write-Log "INSTALL END: $($inst.Name) | Exit code: $code" $lvl
                }
                catch {
                    Write-Log "INSTALL FAILED TO START: $($inst.Name) - $($_.Exception.Message)" "ERROR"
                    [System.Windows.Forms.MessageBox]::Show("Failed to start $($inst.Name):`n`n$($_.Exception.Message)")
                }
            }
            $form.Text = $appTitle
            [System.Windows.Forms.MessageBox]::Show("All selected installers have finished.")
        }
    }
    else {
        # No installers - just show the summary
        [System.Windows.Forms.MessageBox]::Show($msg.Trim(), "Done")
    }
})

# --- Show the window ----------------------------------------
# Briefly force the window on top so it doesn't open behind others
$form.TopMost = $true
$form.Add_Shown({
    $form.Activate()
    $form.TopMost = $false
})

[void]$form.ShowDialog()   # Display the window and wait until it's closed
Write-Log "===== Installer closed ====="
$form.Dispose()            # Free up memory when done
