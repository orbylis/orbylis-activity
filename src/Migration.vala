/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Orbylis Desktop Project
 */

/* History kept under the ontology's address from before the system was renamed. TinySPARQL can't rename an ontology
 * (it fails with "table already exists"), so what it holds is copied into a new database. The old one is set aside,
 * and removed once all of it is past keeping, or when something is to be forgotten. */
namespace Activity.Migration {
    private const string OLD_PREFIX = "PREFIX old: <http://oculusdesktop.com/ontology/activity#> ";
    private const string NEW_PREFIXES = "PREFIX oa: <http://orbylis.org/ontology/activity#> ";

    /* No dot in the suffix: TinySPARQL takes a path with one for the database file itself, not its folder */
    private static File sibling (File directory, string suffix) {
        return directory.get_parent ().get_child (directory.get_basename () + suffix);
    }

    public static File old_copy (File directory) {
        return sibling (directory, "-oculus");
    }

    public static void remove (File directory) throws GLib.Error {
        if (!directory.query_exists ()) {
            return;
        }
        var files = directory.enumerate_children (FileAttribute.STANDARD_NAME, FileQueryInfoFlags.NOFOLLOW_SYMLINKS);
        FileInfo? info;
        while ((info = files.next_file ()) != null) {
            directory.get_child (info.get_name ()).delete ();
        }
        directory.delete ();
    }

    /* Stopped between the two renames: the new database was complete by then */
    public static void finish (File directory) throws GLib.Error {
        var staging = sibling (directory, "-new");
        if (!directory.query_exists () && old_copy (directory).query_exists () && staging.query_exists ()) {
            staging.move (directory, FileCopyFlags.NO_FALLBACK_FOR_MOVE);
        }
    }

    public static bool needed (File directory) throws GLib.Error {
        if (!directory.get_child ("meta.db").query_exists ()) {
            return false;
        }
        var old = Tracker.Sparql.Connection.@new (Tracker.Sparql.ConnectionFlags.READONLY, directory, null);
        var cursor = old.query (OLD_PREFIX + "ASK { old:ActivityEvent a rdfs:Class }");
        var found = cursor.next () && cursor.get_boolean (0);
        cursor.close ();
        old.close ();
        return found;
    }

    public static void run (File directory, File ontology) throws GLib.Error {
        var staging = sibling (directory, "-new");
        remove (staging);
        var old = Tracker.Sparql.Connection.@new (Tracker.Sparql.ConnectionFlags.READONLY, directory, null);
        var target = Tracker.Sparql.Connection.@new (Tracker.Sparql.ConnectionFlags.NONE, staging, ontology);
        var batch = target.create_batch ();
        var resources = new HashTable<string, Tracker.Resource> (str_hash, str_equal);

        var cursor = old.query (
            OLD_PREFIX + "SELECT ?o ?type ?kind ?url ?title ?source WHERE { ?o a old:ActivityObject ; a ?type . "
            + "OPTIONAL { ?o old:kind ?kind } OPTIONAL { ?o old:url ?url } "
            + "OPTIONAL { ?o old:title ?title } OPTIONAL { ?o old:source ?source } }"
        );
        string[] object_fields = { "oa:kind", "oa:url", "oa:title", "oa:source" };
        while (cursor.next ()) {
            var iri = cursor.get_string (0);
            var resource = resources[iri];
            if (resource == null) {
                resource = new Tracker.Resource (iri);
                for (var i = 0; i < object_fields.length; i++) {
                    unowned string? value = cursor.get_string (i + 2);
                    if (value != null) {
                        resource.set_string (object_fields[i], value);
                    }
                }
                resources[iri] = resource;
            }
            // Its classes come one to a row
            var type = cursor.get_string (1).replace ("oculusdesktop.com/", "orbylis.org/");
            resource.add_uri ("rdf:type", type);
        }
        cursor.close ();
        foreach (unowned Tracker.Resource resource in resources.get_values ()) {
            batch.add_resource (null, resource);
        }

        var events = 0;
        cursor = old.query (
            OLD_PREFIX + "SELECT ?e ?time ?verb ?app ?appName ?seconds ?o WHERE { ?e a old:ActivityEvent . "
            + "OPTIONAL { ?e old:time ?time } OPTIONAL { ?e old:verb ?verb } OPTIONAL { ?e old:app ?app } "
            + "OPTIONAL { ?e old:appName ?appName } OPTIONAL { ?e old:seconds ?seconds } "
            + "OPTIONAL { ?e old:object ?o } }"
        );
        while (cursor.next ()) {
            var resource = new Tracker.Resource (cursor.get_string (0));
            resource.set_uri ("rdf:type", "oa:ActivityEvent");
            unowned string? time = cursor.get_string (1);
            if (time != null) {
                resource.set_datetime ("oa:time", new DateTime.from_iso8601 (time, null));
            }
            unowned string? verb = cursor.get_string (2);
            if (verb != null) {
                resource.set_string ("oa:verb", verb);
            }
            unowned string? app = cursor.get_string (3);
            if (app != null) {
                resource.set_string ("oa:app", app);
            }
            unowned string? app_name = cursor.get_string (4);
            if (app_name != null) {
                resource.set_string ("oa:appName", app_name);
            }
            if (cursor.is_bound (5)) {
                resource.set_int64 ("oa:seconds", cursor.get_integer (5));
            }
            unowned string? object = cursor.get_string (6);
            if (object != null) {
                resource.set_uri ("oa:object", object);
            }
            batch.add_resource (null, resource);
            events++;
        }
        cursor.close ();
        batch.execute ();

        cursor = target.query (NEW_PREFIXES + "SELECT (COUNT (?e) AS ?n) WHERE { ?e a oa:ActivityEvent }");
        var copied = cursor.next () ? cursor.get_integer (0) : -1;
        cursor.close ();
        target.close ();
        old.close ();
        if (copied != events) {
            throw new IOError.FAILED ("only %d of %d events of the old history were copied", (int) copied, events);
        }

        directory.move (old_copy (directory), FileCopyFlags.NO_FALLBACK_FOR_MOVE);
        staging.move (directory, FileCopyFlags.NO_FALLBACK_FOR_MOVE);
        message ("Copied %d events of history from before the rename", events);
    }
}
