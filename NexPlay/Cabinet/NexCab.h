// NexCab.h (12.5.1): unpacks the Microsoft cabinet inside a self-extracting .exe (RPG Maker XP/VX/VX Ace "Compress Game
// Data") with libmspack (LGPL-2.1, third_party/libmspack). iOS's libarchive takes a decoy for the cabinet and its LZX decoder
// fails on them (found by Empo, https://github.com/mateo-m/empo-app, whose copy of libmspack and header check this uses).
#ifndef NEXCAB_H
#define NEXCAB_H

/// Where the cabinet starts that makes up at least half of the file, or -1. -2 = there is one, but the file ends before it does.
long long nexcab_find(const char *path);

/// Asked before every file: writes its target path into `target` and returns 0, or 1 to leave it out, or -1 to stop.
typedef int (*nexcab_name_fn)(void *context, const char *name, int isUTF8, long long size, char *target, int targetSize);
/// Called while writing; anything but 0 stops.
typedef int (*nexcab_wrote_fn)(void *context, int bytes);

/// 0 = done, 1 = no cabinet, 2 = failed (`problem` says why), 3 = stopped, 4 = the disk is full.
int nexcab_extract(const char *path, void *context, nexcab_name_fn name, nexcab_wrote_fn wrote, char *problem, int problemSize);

#endif
