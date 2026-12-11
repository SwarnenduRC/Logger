// Consumer smoke test: uses only the public <logger/...> spelling, starts a real thread,
// and calls a symbol that exists only in the compiled library.
#include <logger/LOGGER_MACROS.hpp>

#include <iostream>
#include <thread>

using namespace logger;   // the macros call logger:: helpers unqualified

int main()
{
    std::thread worker([] { LOG_INFO("smoke-info"); });
    worker.join();
    LOG_DBG("smoke-dbg");

    const std::string name = Logger::covertLogTypeEnumToString(LOG_TYPE::LOG_INFO);   // compiled symbol
#if defined(DEBUG) || (__DEBUG__)
    std::cout << "DEBUG_DEFINED=1\n";
#else
    std::cout << "DEBUG_DEFINED=0\n";
#endif
    return name.empty() ? 1 : 0;
}
