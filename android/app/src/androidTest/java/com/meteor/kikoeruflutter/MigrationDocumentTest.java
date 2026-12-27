package com.meteor.kikoeruflutter;

import android.net.Uri;
import android.provider.DocumentsContract;
import org.junit.Test;
import static org.junit.Assert.*;

public class MigrationDocumentTest {
    private static final String AUTHORITY = "com.android.externalstorage.documents";

    @Test public void migrationOnlyUsesSelectedLocalTreeAndFinishedDocuments() {
        String folder = "primary:Download/移行";
        Uri tree = DocumentsContract.buildTreeDocumentUri(AUTHORITY, folder);
        Uri checked = MigrationDocument.checkedDocument(tree, true);
        assertEquals(folder, DocumentsContract.getTreeDocumentId(checked));
        assertEquals(folder, DocumentsContract.getDocumentId(checked));
        String file = folder + "/Beta.hiraukan";
        Uri doc = DocumentsContract.buildDocumentUri(AUTHORITY, file);
        assertEquals(doc, MigrationDocument.checkedDocument(doc, false));
        for (Uri bad : new Uri[] {
            DocumentsContract.buildDocumentUri("other.provider", file),
            DocumentsContract.buildDocumentUri(AUTHORITY, file + ".partial"),
            DocumentsContract.buildDocumentUri(AUTHORITY, "primary:../Beta.hiraukan"),
            DocumentsContract.buildDocumentUri(AUTHORITY, "usb:Beta.hiraukan"),
            DocumentsContract.buildDocumentUri(AUTHORITY, "primary:Download\\Beta.hiraukan")
        }) {
            try {
                MigrationDocument.checkedDocument(bad, false);
                fail("Accepted " + bad);
            } catch (IllegalArgumentException expected) { }
        }
    }
}
