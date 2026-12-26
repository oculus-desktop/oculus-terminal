/*
 * Copyright 2026 Oculus Desktop Project
 * SPDX-License-Identifier: GPL-3.0-or-later
 */

// Path handling, and which program opens a link. Everything is read from private XDG folders.

string tmp;

// The fixture of the cases that need files: a folder of its own
string work;

void work_up () {
    try {
        work = DirUtils.make_tmp ("utils-work-XXXXXX");
    } catch (FileError e) {
        error (e.message);
    }
}

void work_down () {
    Posix.system ("rm -rf " + Shell.quote (work));
}

void test_sanitize_path () {
    var home = Environment.get_home_dir ();
    assert_cmpstr (Terminal.Utils.sanitize_path ("~/a", "/srv/here"), CompareOperator.EQ, "file://" + home + "/a");
    assert_cmpstr (Terminal.Utils.sanitize_path ("./a", "/srv/here", false), CompareOperator.EQ, "/srv/here/a");
    // A bare name is taken to be in the shell's folder
    assert_cmpstr (Terminal.Utils.sanitize_path ("a", "/srv/here", false), CompareOperator.EQ, "/srv/here/a");
    assert_cmpstr (Terminal.Utils.sanitize_path ("../a", "/srv/here", false), CompareOperator.EQ, "/srv/a");
    assert_cmpstr (Terminal.Utils.sanitize_path ("../a", "/srv/here/", false), CompareOperator.EQ, "/srv/a");
    assert_cmpstr (Terminal.Utils.sanitize_path ("../a", "/", false), CompareOperator.EQ, "/a");
    // Escapes are decoded, doubled slashes and line ends removed, and a given scheme is kept
    assert_cmpstr (Terminal.Utils.sanitize_path ("sftp://host//a%20b\n", "/srv"), CompareOperator.EQ, "sftp://host/a b");
    assert_null (Terminal.Utils.sanitize_path ("/a%zz", "/srv"));
}

void test_parent_path () {
    assert_cmpstr (Terminal.Utils.get_parent_path_from_path ("/a/b/c"), CompareOperator.EQ, "/a/b/");
    assert_cmpstr (Terminal.Utils.get_parent_path_from_path ("/a/b/"), CompareOperator.EQ, "/a/");
    assert_cmpstr (Terminal.Utils.get_parent_path_from_path ("/"), CompareOperator.EQ, "/");
    assert_cmpstr (Terminal.Utils.get_parent_path_from_path ("name"), CompareOperator.EQ, "/");
}

// Only an existing local file or folder can be opened in a tab, and a file means its folder
void test_local_uri () {
    var file = Path.build_filename (work, "note.txt");
    try {
        FileUtils.set_contents (file, "x");
    } catch (FileError e) {
        error (e.message);
    }

    string path;
    assert_true (Terminal.Utils.valid_local_uri (work, out path));
    // A bare path comes back with its first slash doubled, which names the same folder
    assert_cmpstr (path, CompareOperator.EQ, "/" + work);
    assert_true (Terminal.Utils.valid_local_uri ("file://" + file, out path));
    assert_cmpstr (path, CompareOperator.EQ, work);
    assert_false (Terminal.Utils.valid_local_uri ("https://example.com/", out path));
    assert_false (Terminal.Utils.valid_local_uri (work + "/missing", out path));
    assert_false (Terminal.Utils.valid_local_uri ("file:///a b\x01%zz", out path));
}

void test_default_app () {
    assert_null (Terminal.Utils.get_default_app_for_uri (null));
    // By scheme
    var app = Terminal.Utils.get_default_app_for_uri ("x-termtest://somewhere");
    assert_cmpstr (app.get_id (), CompareOperator.EQ, "opener.desktop");
    // By the name of the file
    app = Terminal.Utils.get_default_app_for_uri (Path.build_filename (work, "readme.txt"));
    assert_cmpstr (app.get_id (), CompareOperator.EQ, "opener.desktop");
    // By looking at what is there, when the name says nothing
    var dir = Path.build_filename (work, "folder");
    DirUtils.create (dir, 0700);
    app = Terminal.Utils.get_default_app_for_uri (dir);
    assert_cmpstr (app.get_id (), CompareOperator.EQ, "opener.desktop");
}

public int main (string[] args) {
    try {
        tmp = DirUtils.make_tmp ("utils-test-XXXXXX");
        var apps = Path.build_filename (tmp, "data", "applications");
        DirUtils.create_with_parents (apps, 0700);
        var types = "x-scheme-handler/x-termtest;text/plain;inode/directory";
        FileUtils.set_contents (Path.build_filename (apps, "opener.desktop"),
                                "[Desktop Entry]\nType=Application\nName=Opener\nExec=true %U\nMimeType=" + types + ";\n");
        var list = "[Default Applications]\n";
        foreach (unowned var type in types.split (";")) {
            list += type + "=opener.desktop\n";
        }
        FileUtils.set_contents (Path.build_filename (apps, "mimeapps.list"), list);
        Environment.set_variable ("HOME", tmp, true);
        Environment.set_variable ("XDG_DATA_HOME", Path.build_filename (tmp, "data"), true);
        Environment.set_variable ("XDG_CONFIG_HOME", Path.build_filename (tmp, "config"), true);
        Environment.set_variable ("GIO_USE_VFS", "local", true);
    } catch (Error e) {
        error (e.message);
    }

    Test.init (ref args);
    Test.add_func ("/utils/sanitize-path", test_sanitize_path);
    Test.add_func ("/utils/parent-path", test_parent_path);
    var files = new TestSuite ("files");
    files.add (new TestCase ("local-uri", work_up, test_local_uri, work_down));
    files.add (new TestCase ("default-app", work_up, test_default_app, work_down));
    TestSuite.get_root ().add_suite ((owned) files);
    var result = Test.run ();
    Posix.system ("rm -rf " + Shell.quote (tmp));
    return result;
}
