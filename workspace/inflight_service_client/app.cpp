#include "mros2.h"
#include "std_msgs/msg/string.hpp"
#include "std_msgs/msg/int64.hpp"

#include "cmsis_os.h"
#include "netif.h"
#include "netif_wasm_add.h"

#include <chrono>
#include <condition_variable>
#include <future>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "service_msgs/msg/add_two_int_client.hpp"

void userCallback(std_msgs::msg::Int64 *msg)
{
  // printf("subscribed msg: calculation sum:'%ld'\r\n", msg->data);
}

int main(int argc, char *argv[])
{
  netif_wasm_add(NETIF_IPADDR, NETIF_NETMASK);

  osKernelStart();

  printf("mros2-wasm start!\r\n");
  printf("app name: inflight_service_client\r\n");
  mros2::init(0, NULL);
  MROS2_DEBUG("mROS 2 initialization is completed\r\n");

  mros2::Node node = mros2::Node::create_node("mros2_node");

  mros2::Publisher pub = node.create_client<service_msgs::msg::add_two_int_client>("add_two_ints", 10);

  mros2::wait_service(1);

  MROS2_INFO("ready to pub/sub message\r\n");

  auto start_time = std::chrono::high_resolution_clock::now();
  uint64_t app_id = 1;
  while (1)
  {
    auto msg = service_msgs::msg::add_two_int_client();
    msg.a = static_cast<int64_t>(app_id);
    msg.b = 3;

    uint32_t request_id = 0;
    auto response = pub.async_send_request(msg, &request_id);

    printf("INFLIGHT_REQ_SENT %llu\n", static_cast<unsigned long long>(app_id));
    fflush(stdout);
    printf("INFLIGHT_REQUEST_ID %llu %u\n",
           static_cast<unsigned long long>(app_id), request_id);
    fflush(stdout);

    if (response.wait_for(std::chrono::seconds(2)) != std::future_status::ready)
    {
      printf("INFLIGHT_TIMEOUT %llu\n", static_cast<unsigned long long>(app_id));
      fflush(stdout);
      mros2::cancel_service_request(request_id);
    }
    else
    {
      const std::vector<uint8_t> response_frame = response.get();
      if (response_frame.size() < 4)
      {
        printf("INFLIGHT_INVALID_REPLY %llu size=%zu\n",
               static_cast<unsigned long long>(app_id), response_frame.size());
        fflush(stdout);
      }
      else
      {
        std_msgs::msg::Int64 msg_test;
        msg_test.copyFromBuf(&response_frame[4]);
        printf("INFLIGHT_REPLY %llu %lld\n",
               static_cast<unsigned long long>(app_id),
               static_cast<long long>(msg_test.data));
        fflush(stdout);
      }
    }

    ++app_id;
    osDelay(3000);
  }

  mros2::spin();
  return 0;
}
