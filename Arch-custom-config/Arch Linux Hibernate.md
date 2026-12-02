
Panduan Konfigurasi Hibernate di Arch Linux (Hyprland + NVIDIA + UKI)

Dokumentasi ini dirancang khusus untuk konfigurasi sistem dengan spesifikasi:

- **OS:** Arch Linux (Kernel `linux` / `linux-lts`)
- **Bootloader:** `systemd-boot` dengan **Unified Kernel Image (UKI)**
- **Window Manager:** Hyprland
- **GPU:** NVIDIA (RTX 3050 Mobile)
- **Partisi:** Root (`/`) terbatas dan `/home` terpisah (ext4)

## 1. Persiapan Hardware & BIOS (Dual-Boot Windows)

**Matikan Fast Startup di Windows:** Buka _Control Panel > Power Options > Choose what the power buttons do_, lalu hilangkan centang pada **Turn on fast startup** agar partisi dan status perangkat keras tidak terkunci saat masuk ke Linux.



## 2. Konfigurasi Driver & Manajemen Daya NVIDIA
   
Wajib diaktifkan agar memori VRAM NVIDIA tersimpan dengan benar sebelum sistem mati dan tidak menyebabkan layar hitam saat bangun.

- **Aktifkan service suspend/hibernate NVIDIA:**

	```bash
	sudo systemctl enable nvidia-suspend.service nvidia-hibernate.service nvidia-resume.service
	```

- **Aktifkan _Preserve Video Memory Allocations_:**

	```bash
	echo "options nvidia NVreg_PreserveVideoMemoryAllocations=1 NVreg_TemporaryFilePath=/var/tmp" | sudo tee /etc/modprobe.d/nvidia-power-management.conf
	```


## 3. Membuat Swapfile di `/home` (16 GB)

Karena _zram_ berada di RAM dan kapasitas partisi `/` terbatas, _swapfile_ fisik dibuat di `/home` sesuai kapasitas RAM (16 GB).

> [!CAUTION]
> Untuk alokasi sebenarnya, aku menggunakan 20 GB!

1. **Buat dan aktifkan `/home/swapfile`:**
    
    ```bash
    sudo mkswap -U clear --size 16G --file /home/swapfile
    sudo swapon /home/swapfile
    ```

    
2. **Daftarkan ke `/etc/fstab` agar otomatis aktif saat booting:**
    
    ```bash
    echo '/home/swapfile none swap defaults 0 0' | sudo tee -a /etc/fstab
    ```
    
2. **Ambil nilai `UUID` dan `resume_offset`:**

    ```bash
    echo "resume=UUID=$(findmnt -no UUID -T /home/swapfile) resume_offset=$(sudo filefrag -v /home/swapfile | awk '$1=="0:" {print substr($4, 1, length($4)-2)}')"
    ```

    
    _(Simpan output ini untuk digunakan pada Langkah 5)._

## 4. Menambahkan Hook `resume` di `mkinitcpio`

1. Buka file konfigurasi `mkinitcpio`:

	```bash
	sudo nvim /etc/mkinitcpio.conf
	```

2. Tambahkan **`resume`** pada array `HOOKS` tepat setelah `udev`:

	```text
	HOOKS=(base udev resume autodetect microcode modconf kms keyboard keymap consolefont block filesystems fsck)
	```



## 5. Mengatur Parameter Kernel pada UKI (`/etc/kernel/cmdline`)

Karena sistem menggunakan Unified Kernel Image (`.efi`), parameter kernel diatur melalui `/etc/kernel/cmdline` (bukan di `/boot/loader/entries/*.conf`).

1. **Edit `/etc/kernel/cmdline`:**
    
    ```bash
    sudo nvim /etc/kernel/cmdline
    ```

    
2. **Pastikan baris parameter memuat parameter root, NVIDIA/ASUS fix, serta `resume` dan `resume_offset` dari Langkah 3 (dalam satu baris tanpa Enter):**
    
    ```text
    root=PARTUUID=54dc0e63-6809-480b-9559-e9f329e93360 zswap.enabled=0 rw rootfstype=ext4 nvidia_drm.fbdev=1 acpi_backlight=native pcie_aspm=off resume=UUID=NILAI_UUID_ANDA resume_offset=NILAI_OFFSET_ANDA
    ```
    
    _(Catatan: Jika instalasi ulang memformat ulang partisi root, sesuaikan `PARTUUID` dengan partisi `/` yang baru)._
2. **Bangun ulang image UKI (`.efi`):**
    
    ```bash
    sudo mkinitcpio -P
    ```
    

## 6. Mengizinkan `systemd-logind` Membaca `/home`

Secara bawaan, `systemd-logind` memblokir akses ke direktori `/home` (`ProtectHome=yes`), yang menyebabkan `systemctl hibernate` gagal dengan pesan `No such file or directory`.

1. **Buat file override untuk `systemd-logind.service`:**
    
    ```bash
    sudo mkdir -p /etc/systemd/system/systemd-logind.service.d
    sudo tee /etc/systemd/system/systemd-logind.service.d/override.conf << 'EOF'
    [Service]
    ProtectHome=read-only
    EOF
    ```
    
1. **Muat ulang konfigurasi systemd dan reboot:**
    
    ```bash
    sudo systemctl daemon-reload
    reboot
    ```

## 7. Verifikasi & Otomatisasi (Opsional)

Cek Setelah Reboot

- Pastikan parameter `resume` aktif di kernel:
    
    ```bash
    cat /proc/cmdline
    ```
    
- Uji coba hibernate secara manual:
    
    ```bash
    systemctl hibernate
    ```


---

## Ubah Aksi Tutup Layar Laptop (Lid Switch) ke Hibernate

Agar menutup layar laptop langsung memicu Hibernate (bukan Suspend):

```bash
sudo mkdir -p /etc/systemd/logind.conf.d
sudo tee /etc/systemd/logind.conf.d/lid.conf << 'EOF'
[Login]
HandleLidSwitch=hibernate
HandleLidSwitchExternalPower=hibernate
EOF
```

