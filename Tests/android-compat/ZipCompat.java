import java.io.*;
import java.util.*;
import java.util.zip.*;

/** Cross-checks with java.util.zip, the same classes Android 3.2.1 (IosBackup) uses.
 *  read <zip>: the IosBackup.read loop (ZipInputStream) plus ZipFile; prints entries/bytes.
 *  make <android-fixture.zip> <out.zip> <padMB> <bigMB>: writes a backup like IosBackup.write (deflated JSON via
 *  putNextEntry, media STORED with precomputed CRC) with an unreferenced pad entry first so the stickers sit past
 *  4 GB (real ZIP64), and the first sticker's file replaced by a bigMB file. */
public class ZipCompat {
    public static void main(String[] a) throws Exception {
        if (a[0].equals("read")) {
            long bytes = 0; int n = 0; boolean manifest = false;
            byte[] buf = new byte[64 * 1024];
            try (ZipInputStream z = new ZipInputStream(new BufferedInputStream(new FileInputStream(a[1])))) {
                ZipEntry e;
                while ((e = z.getNextEntry()) != null) {
                    if (e.isDirectory()) continue;
                    n++; if (e.getName().equals("sticker-vault-manifest.json")) manifest = true;
                    int r; while ((r = z.read(buf)) > 0) bytes += r;
                    z.closeEntry();
                }
            }
            int zf;
            try (ZipFile f = new ZipFile(a[1])) { zf = f.size(); }
            System.out.println("ZipInputStream entries=" + n + " bytes=" + bytes + " manifest=" + manifest + " ZipFile entries=" + zf);
            if (!manifest || n != zf) System.exit(1);
        } else {
            long pad = Long.parseLong(a[3]) << 20, big = Long.parseLong(a[4]) << 20;
            try (ZipFile src = new ZipFile(a[1]);
                 ZipOutputStream z = new ZipOutputStream(new BufferedOutputStream(new FileOutputStream(a[2]), 256 * 1024))) {
                List<ZipEntry> media = new ArrayList<>();
                for (Enumeration<? extends ZipEntry> en = src.entries(); en.hasMoreElements(); ) {
                    ZipEntry e = en.nextElement();
                    if (e.getName().startsWith("files/")) { media.add(e); continue; }
                    z.putNextEntry(new ZipEntry(e.getName()));
                    src.getInputStream(e).transferTo(z);
                }
                byte[] blk = new byte[1 << 20];
                stored(z, "pad.bin", pad, blk);
                Random rnd = new Random(42); rnd.nextBytes(blk);
                blk[0] = (byte) 0x89; blk[1] = 'P'; blk[2] = 'N'; blk[3] = 'G';
                for (int i = 0; i < media.size(); i++) {
                    ZipEntry m = media.get(i);
                    if (i == 0) { stored(z, m.getName(), big, blk); continue; }
                    byte[] d = src.getInputStream(m).readAllBytes();
                    CRC32 c = new CRC32(); c.update(d);
                    ZipEntry e = new ZipEntry(m.getName());
                    e.setMethod(ZipEntry.STORED); e.setSize(d.length); e.setCompressedSize(d.length); e.setCrc(c.getValue());
                    z.putNextEntry(e); z.write(d); z.closeEntry();
                }
            }
            System.out.println("made " + a[2] + " " + new File(a[2]).length());
        }
    }
    static void stored(ZipOutputStream z, String name, long len, byte[] blk) throws IOException {
        CRC32 c = new CRC32();
        for (long w = 0; w < len; w += blk.length) c.update(blk, 0, (int) Math.min(blk.length, len - w));
        ZipEntry e = new ZipEntry(name);
        e.setMethod(ZipEntry.STORED); e.setSize(len); e.setCompressedSize(len); e.setCrc(c.getValue());
        z.putNextEntry(e);
        for (long w = 0; w < len; w += blk.length) z.write(blk, 0, (int) Math.min(blk.length, len - w));
        z.closeEntry();
    }
}
