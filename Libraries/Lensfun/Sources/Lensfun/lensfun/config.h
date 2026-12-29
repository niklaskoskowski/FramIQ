// Written by hand for FramIQ in place of Lensfun's CMake step.
#ifndef __CONFIG_H__
#define __CONFIG_H__
#define CONF_PACKAGE "lensfun"
#define CONF_VERSION "0.3.4.0"
#define CONF_COMPILER_GCC 1
// FramIQ hands over the database itself and never loads one from these places.
#define CONF_DATADIR "/nonexistent/lensfun"
#define SYSTEM_DB_UPDATE_PATH "/nonexistent/lensfun-updates"
#define DATABASE_SUBDIR "version_1"
#define CONF_LENSFUN_INTERNAL
#endif
