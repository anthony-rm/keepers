// Task 1 probe, path (b): does an NSOpenPanel (Powerbox / user-selected file)
// grant read access to a TCC-protected .photoslibrary?
//
// Run with:  osascript -l JavaScript scripts/probe_picker.js
//
// The user picks the library in the panel. The script then tries to read
// database/Photos.sqlite in-process (Foundation) and copies it to the app data
// dir with Foundation too, so the result reflects only this process's grant.
// It also re-tests the copy from a child shell process (doShellScript) to see
// whether the grant propagates to a helper process — which matters for the
// real app, where Python copies the DB after pywebview's picker returns.

ObjC.import('Foundation');
ObjC.import('AppKit');

function log(s) { console.log(s); }

function tryRead(path) {
  const data = $.NSData.dataWithContentsOfFile(path);
  if (!data || data.isNil()) return null;
  return data.length;
}

function run() {
  const panel = $.NSOpenPanel.openPanel;
  panel.setTitle('Keepers probe — pick a .photoslibrary');
  panel.setCanChooseDirectories(true);
  panel.setCanChooseFiles(false);
  panel.setAllowsMultipleSelection(false);
  panel.setTreatsFilePackagesAsDirectories(false);

  const resp = panel.runModal;
  if (resp !== $.NSModalResponseOK) return 'CANCELLED by user';
  const libPath = ObjC.unwrap(panel.URLs.objectAtIndex(0).path);
  log('picked          : ' + libPath);

  const db = libPath + '/database/Photos.sqlite';
  const n = tryRead(db);
  log('NSData read     : ' + (n === null ? 'DENIED (nil)' : 'OK, ' + n + ' bytes'));
  if (n === null) return 'PICKER GRANT DOES NOT COVER DB READ';

  // Copy with Foundation from this process.
  const dest = ObjC.unwrap($.NSHomeDirectory()) +
    '/Library/Application Support/Keepers/Photos.sqlite';
  $.NSFileManager.defaultManager.createDirectoryAtPathWithIntermediateDirectoriesAttributesError(
    dest.replace(/\/Photos\.sqlite$/, ''), true, $(), $());
  $.NSFileManager.defaultManager.copyItemAtPathToPathError(db, dest, $());
  const copied = tryRead(dest);
  log('copy (same pid) : ' + (copied === null ? 'FAILED' : 'OK, ' + copied + ' bytes'));

  // Does a child shell process inherit the grant? (Matters because the real
  // app runs the copy in Python, not in the picker's process.)
  const app = Application.currentApplication();
  app.includeStandardAdditions = true;
  const childDest = '/tmp/keepers_child_copy.sqlite';
  const cmd = '/bin/cp ' + JSON.stringify(db).replace(/^"|"$/g, "'") + ' ' + childDest +
    '; echo "exit=$?"; ls -l ' + childDest;
  let childOut = '';
  try {
    childOut = app.doShellScript(cmd);
  } catch (e) {
    childOut = 'doShellScript error: ' + e;
  }
  log('child shell     :\n' + childOut);
  return 'DONE';
}