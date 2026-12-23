package ru.hondaconnect.carplayclock;

import java.io.DataInputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;

final class LocalAdb {
    private static final int CNXN = 0x4e584e43;
    private static final int OPEN = 0x4e45504f;
    private static final int OKAY = 0x59414b4f;
    private static final int WRTE = 0x45545257;
    private static final int CLSE = 0x45534c43;
    private static final int LOCAL_ID = 1;

    private static final class Packet {
        int command, arg0, arg1;
        byte[] data;
    }

    private static void send(OutputStream out, int command, int arg0, int arg1,
                             byte[] data) throws IOException {
        int checksum = 0;
        for (byte value : data) checksum += value & 0xff;
        byte[] header = ByteBuffer.allocate(24).order(ByteOrder.LITTLE_ENDIAN)
                .putInt(command).putInt(arg0).putInt(arg1).putInt(data.length)
                .putInt(checksum).putInt(~command).array();
        out.write(header);
        out.write(data);
        out.flush();
    }

    private static Packet read(DataInputStream in) throws IOException {
        byte[] header = new byte[24];
        in.readFully(header);
        ByteBuffer b = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN);
        Packet p = new Packet();
        p.command = b.getInt();
        p.arg0 = b.getInt();
        p.arg1 = b.getInt();
        int length = b.getInt();
        b.getInt(); // Modern ADB versions may omit the checksum.
        if (b.getInt() != ~p.command || length < 0 || length > 1024 * 1024) {
            throw new IOException("Invalid ADB packet");
        }
        p.data = new byte[length];
        in.readFully(p.data);
        return p;
    }

    static boolean available() {
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress("127.0.0.1", 5555), 500);
            return true;
        } catch (IOException e) {
            return false;
        }
    }

    static boolean start(String password) throws IOException {
        byte[] empty = new byte[0];
        try (Socket socket = new Socket()) {
            socket.connect(new InetSocketAddress("127.0.0.1", 5555), 1000);
            socket.setSoTimeout(8000);
            DataInputStream in = new DataInputStream(socket.getInputStream());
            OutputStream out = socket.getOutputStream();
            send(out, CNXN, 0x01000000, 4096,
                    "host::\0".getBytes(StandardCharsets.UTF_8));
            if (read(in).command != CNXN) {
                throw new IOException("Local ADB requires authentication");
            }
            String command = "shell:su root /system/bin/sh "
                    + "/data/local/tmp/honda-carplay-clock/boot.sh\0";
            send(out, OPEN, LOCAL_ID, 0, command.getBytes(StandardCharsets.UTF_8));
            Packet opened = read(in);
            if (opened.command != OKAY || opened.arg1 != LOCAL_ID) {
                throw new IOException("ADB shell did not open");
            }
            int remote = opened.arg0;
            send(out, WRTE, LOCAL_ID, remote,
                    (password + "\n").getBytes(StandardCharsets.UTF_8));
            StringBuilder output = new StringBuilder();
            for (int i = 0; i < 80; i++) {
                Packet p = read(in);
                if (p.command == WRTE) {
                    send(out, OKAY, LOCAL_ID, remote, empty);
                    output.append(new String(p.data, StandardCharsets.UTF_8));
                    if (output.indexOf("CLOCK_BOOT_OK") >= 0) {
                        send(out, CLSE, LOCAL_ID, remote, empty);
                        return true;
                    }
                    if (output.length() > 16384) {
                        throw new IOException("Unexpected root shell output");
                    }
                } else if (p.command == CLSE) {
                    send(out, CLSE, LOCAL_ID, remote, empty);
                    return false;
                } else if (p.command != OKAY) {
                    throw new IOException("Unexpected ADB shell packet");
                }
            }
            return false;
        }
    }
}
