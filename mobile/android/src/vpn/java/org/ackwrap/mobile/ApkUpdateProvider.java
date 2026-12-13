package org.ackwrap.mobile;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.provider.OpenableColumns;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.util.List;
import java.util.Locale;

/** Read-only ContentProvider exposing verified staged APKs to the system package installer. */
public final class ApkUpdateProvider extends ContentProvider {
    static final String MIME_TYPE = "application/vnd.android.package-archive";

    static Uri uriForFile(Context context, File file) {
        return new Uri.Builder()
                .scheme("content")
                .authority(context.getPackageName() + ".update_provider")
                .appendPath(file.getName())
                .build();
    }

    static File updatesDir(Context context) throws IOException {
        return new File(new File(context.getFilesDir(), "ackwrap"), "updates").getCanonicalFile();
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public String getType(Uri uri) {
        return MIME_TYPE;
    }

    @Override
    public Cursor query(
            Uri uri,
            String[] projection,
            String selection,
            String[] selectionArgs,
            String sortOrder) {
        final File target;
        try {
            target = resolveApkFile(uri);
        } catch (FileNotFoundException e) {
            return null;
        }
        String[] columns = projection != null
                ? projection
                : new String[]{OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE};
        String[] names = new String[columns.length];
        Object[] values = new Object[columns.length];
        int count = 0;
        for (String col : columns) {
            if (OpenableColumns.DISPLAY_NAME.equals(col)) {
                names[count] = OpenableColumns.DISPLAY_NAME;
                values[count] = target.getName();
                count++;
            } else if (OpenableColumns.SIZE.equals(col)) {
                names[count] = OpenableColumns.SIZE;
                values[count] = target.length();
                count++;
            }
        }
        String[] finalNames = new String[count];
        Object[] finalValues = new Object[count];
        System.arraycopy(names, 0, finalNames, 0, count);
        System.arraycopy(values, 0, finalValues, 0, count);
        MatrixCursor cursor = new MatrixCursor(finalNames, 1);
        cursor.addRow(finalValues);
        return cursor;
    }

    @Override
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode)) {
            throw new SecurityException("ApkUpdateProvider is read-only");
        }
        File target = resolveApkFile(uri);
        return ParcelFileDescriptor.open(target, ParcelFileDescriptor.MODE_READ_ONLY);
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
        throw new UnsupportedOperationException("ApkUpdateProvider is read-only");
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException("ApkUpdateProvider is read-only");
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
        throw new UnsupportedOperationException("ApkUpdateProvider is read-only");
    }

    private File resolveApkFile(Uri uri) throws FileNotFoundException {
        Context context = getContext();
        if (context == null) {
            throw new FileNotFoundException("Provider context unavailable");
        }
        List<String> segments = uri == null ? null : uri.getPathSegments();
        if (segments == null || segments.size() != 1) {
            throw new FileNotFoundException("Invalid update URI");
        }
        String name = segments.get(0);
        if (name == null
                || name.isEmpty()
                || ".".equals(name)
                || "..".equals(name)
                || name.indexOf('/') >= 0
                || name.indexOf('\\') >= 0
                || !name.toLowerCase(Locale.ROOT).endsWith(".apk")) {
            throw new FileNotFoundException("Invalid APK file name");
        }
        try {
            File dir = updatesDir(context);
            File target = new File(dir, name).getCanonicalFile();
            if (!dir.equals(target.getParentFile()) || !target.isFile()) {
                throw new FileNotFoundException("Staged APK not found");
            }
            return target;
        } catch (IOException e) {
            throw new FileNotFoundException("Could not resolve staged APK");
        }
    }
}
