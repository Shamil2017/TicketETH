// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title BlockchainTicketing
 * @dev Базовая структура контракта продажи билетов.
 * Пока содержит только хранение данных — без функций.
 */
contract BlockchainTicketing {

    // ---------------------- СТРУКТУРЫ ----------------------

   struct EventData {
    string name;
    uint256 eventTime;
    string location;
    address organizer;

    // --- антиспекуляция ---
    uint256 maxTicketsPerUser;     // лимит покупок на пользователя
    uint256 resalePriceCapWei;     // максимальная цена перепродажи (потолок)
}


    /**
     * @dev Один билет.
     * ticketId → билет.
     */
    struct Ticket {
    uint256 eventId;
    uint256 priceWei;
    address owner;

    bool used;
    bool exists;

    // перепродажа
    bool onResale;            // выставлен ли на перепродажу
    uint256 resalePriceWei;   // цена перепродажи
   }

   /**
    * @dev Событие, которое пишется в лог при создании мероприятия.
    * Это удобно для фронта/клиента: можно слушать логи и получать eventId.
    */
   event EventCreated(uint256 indexed eventId, address indexed organizer, uint256 eventTime, string name);
  

   /// @dev События для логов (удобно проверять в Remix/клиенте)
   event AntiSpecConfigured(uint256 indexed eventId, uint256 maxTicketsPerUser, uint256 resalePriceCapWei);
   event TicketCreated(uint256 indexed ticketId, uint256 indexed eventId, uint256 priceWei);
   event TicketListed(uint256 indexed ticketId, uint256 priceWei);
   event TicketPurchased(uint256 indexed ticketId, uint256 indexed eventId, address indexed buyer, uint256 paidWei);
   event TicketTransferred(uint256 indexed ticketId, address indexed from, address indexed to);
   event TicketResold(uint256 indexed ticketId, address indexed from, address indexed to, uint256 priceWei);
   event TicketUsed(uint256 indexed ticketId, address indexed organizer);


   /**
    * @dev Модификатор: проверяет, что мероприятие существует.
    * Существование определяем по organizer != address(0) (потому что по умолчанию адрес 0).
    */
    modifier eventExists(uint256 eventId) {
       require(eventsData[eventId].organizer != address(0), "Event not found");
      _;
    }

     modifier ticketExists(uint256 ticketId) {
        require(tickets[ticketId].exists, "Ticket not found");
        _;
    }


    // ---------------------- ХРАНИЛИЩЕ ----------------------

    uint256 public nextEventId = 1;     // авто-инкремент id мероприятий
    uint256 public nextTicketId = 1;    // авто-инкремент id билетов

    mapping(uint256 => EventData) public eventsData; // eventId → EventData
    mapping(uint256 => Ticket) public tickets;       // ticketId → Ticket
     /// @dev Счётчик покупок: сколько билетов пользователь купил на конкретное мероприятие
    mapping(uint256 => mapping(address => uint256)) public boughtCount;


    /**
    * @dev Создаёт новое мероприятие и сохраняет его в eventsData.
    *
    * Что делает:
    * 1) Проверяет, что время мероприятия в будущем (иначе нельзя продавать билеты).
    * 2) Берёт новый eventId из nextEventId и увеличивает счётчик.
    * 3) Записывает данные (name, time, location, organizer).
    * 4) Генерирует событие EventCreated (для логов).
    *
    * Кто вызывает:
    * - организатором считается msg.sender (пока без отдельной системы ролей).
    *
    * Возвращает:
    * - eventId созданного мероприятия.
    */
function createEvent(
    string calldata name,
    uint256 eventTime,
    string calldata location
) external returns (uint256) {
    require(bytes(name).length > 0, "Empty name");
    require(bytes(location).length > 0, "Empty location");
    require(eventTime > block.timestamp, "Event time must be in future");

    uint256 eventId = nextEventId;
    nextEventId += 1;

    eventsData[eventId] = EventData({
        name: name,
        eventTime: eventTime,
        location: location,
        organizer: msg.sender,
        maxTicketsPerUser: 0,
        resalePriceCapWei: 0
    });

 
    
    emit EventCreated(eventId, msg.sender, eventTime, name);
    return eventId;
}
/**
 * @dev Возвращает данные мероприятия одним вызовом.
 * Это удобнее, чем вручную смотреть struct в Remix.
 */
function getEvent(uint256 eventId)
    external
    view
    eventExists(eventId)
    returns (string memory name, uint256 eventTime, string memory location, address organizer)
  {
    EventData storage e = eventsData[eventId];
    return (e.name, e.eventTime, e.location, e.organizer);
  }

  /**
   * @dev Организатор настраивает антиспекуляцию для мероприятия:
   * - maxTicketsPerUser: сколько максимум билетов может купить один адрес;
   * - resalePriceCapWei: потолок цены перепродажи (в wei).
   *
   * Как проверять:
   * 1) Создай eventId
   * 2) Вызови configureAntiSpec(eventId, 2, 1 ether)
   * 3) Попробуй купить 3-й билет с одного адреса -> упадёт
   * 4) Попробуй выставить на перепродажу дороже 1 ether -> упадёт
   **/
  function configureAntiSpec(
      uint256 eventId,
      uint256 maxTicketsPerUser,
      uint256 resalePriceCapWei
  ) external eventExists(eventId) {
      require(eventsData[eventId].organizer == msg.sender, "Not event organizer");
      require(maxTicketsPerUser > 0, "maxTicketsPerUser must be > 0");
      require(resalePriceCapWei > 0, "resalePriceCapWei must be > 0");

      eventsData[eventId].maxTicketsPerUser = maxTicketsPerUser;
      eventsData[eventId].resalePriceCapWei = resalePriceCapWei;

      emit AntiSpecConfigured(eventId, maxTicketsPerUser, resalePriceCapWei);
  }

  /**
 * @dev Организатор создаёт пачку билетов для мероприятия с фиксированной ценой.
 * Каждый билет получает уникальный ticketId.
 * Владелец по умолчанию организатор (пока не купят).
 *
 * Как проверять:
 * 1) Создай мероприятие eventId
 * 2) Вызови createTickets(eventId, 0.1 ether, 5)
 * 3) nextTicketId увеличится, появятся TicketCreated в логах
 * 4) tickets(1), tickets(2)... будут принадлежать организатору
 */
function createTickets(
    uint256 eventId,
    uint256 priceWei,
    uint256 amount
) external eventExists(eventId) {
    EventData storage e = eventsData[eventId];
    require(e.organizer == msg.sender, "Not event organizer");
    require(priceWei > 0, "Price must be > 0");
    require(amount > 0, "Amount must be > 0");

    for (uint256 i = 0; i < amount; i++) {
        uint256 ticketId = nextTicketId;
        nextTicketId += 1;

        tickets[ticketId] = Ticket({
            eventId: eventId,
            priceWei: priceWei,
            owner: msg.sender,
            used: false,
            exists: true,
            onResale: false,
            resalePriceWei: 0
        });

        emit TicketCreated(ticketId, eventId, priceWei);
    }
    }

/**
 * @dev Покупка билета у организатора за ETH.
 * Условия:
 * - билет существует
 * - билет относится к eventId
 * - билет ещё не использован
 * - билет сейчас у организатора (значит "первичная продажа")
 * - отправлено msg.value >= priceWei
 * - не превышен лимит покупок на пользователя (если настроен)
 *
 * Что фиксируется:
 * - tickets[ticketId].owner = msg.sender (владение в блокчейне)
 * - boughtCount[eventId][msg.sender] += 1 (для антиспекуляции)
 * - деньги переводятся организатору
 *
 * Как проверять:
 * 1) Создай eventId, выпусти билеты
 * 2) Настрой maxTicketsPerUser = 1
 * 3) Вызови buyTicket(ticketId) с value=priceWei
 * 4) owner изменится на покупателя
 * 5) Повтори покупку второго билета тем же адресом -> упадёт по лимиту
 */
function buyTicket(uint256 ticketId) external payable ticketExists(ticketId) {
    Ticket storage t = tickets[ticketId];
    EventData storage e = eventsData[t.eventId];

    require(!t.used, "Ticket already used");
    require(!t.onResale, "Ticket is on resale (use buyResale)");
    require(t.owner == e.organizer, "Ticket is not sold by organizer");
    require(msg.value >= t.priceWei, "Not enough ETH sent");

    // антиспекуляция: лимит покупок (если configured != 0)
    if (e.maxTicketsPerUser > 0) {
        require(boughtCount[t.eventId][msg.sender] < e.maxTicketsPerUser, "Purchase limit reached");
    }
	// фиксация владения в блокчейне
    t.owner = msg.sender;
    boughtCount[t.eventId][msg.sender] += 1;
	

    // перевод денег организатору
    (bool ok, ) = e.organizer.call{value: t.priceWei}("");
    require(ok, "Payment failed");

    

    emit TicketPurchased(ticketId, t.eventId, msg.sender, t.priceWei);
}

/**
 * @dev Владелец передаёт билет другому адресу (подарок/передача).
 * Перепродажа при этом сбрасывается.
 *
 * Как проверять:
 * 1) Купи билет
 * 2) transferTicket(ticketId, другой_адрес)
 * 3) owner изменится на другой адрес
 */
function transferTicket(uint256 ticketId, address to) external ticketExists(ticketId) {
    require(to != address(0), "Bad recipient");

    Ticket storage t = tickets[ticketId];
    require(t.owner == msg.sender, "Not ticket owner");
    require(!t.used, "Ticket already used");

    t.owner = to;
    t.onResale = false;
    t.resalePriceWei = 0;

    emit TicketTransferred(ticketId, msg.sender, to);
}

/**
 * @dev Владелец выставляет билет на перепродажу по указанной цене.
 * Ограничение антиспекуляции:
 * - цена не должна превышать потолок resalePriceCapWei, если он задан.
 *
 * Как проверять:
 * 1) Настрой resalePriceCapWei = 0.2 ether
 * 2) listForResale(ticketId, 0.3 ether) -> упадёт
 * 3) listForResale(ticketId, 0.2 ether) -> ок
 */
function listForResale(uint256 ticketId, uint256 priceWei) external ticketExists(ticketId) {
    Ticket storage t = tickets[ticketId];
    EventData storage e = eventsData[t.eventId];

    require(t.owner == msg.sender, "Not ticket owner");
    require(!t.used, "Ticket already used");
    require(priceWei > 0, "Price must be > 0");

    if (e.resalePriceCapWei > 0) {
        require(priceWei <= e.resalePriceCapWei, "Resale price too high");
    }

    t.onResale = true;
    t.resalePriceWei = priceWei;

    emit TicketListed(ticketId, priceWei);
}

/**
 * @dev Покупка билета на перепродаже.
 * Деньги отправляются текущему владельцу (продавцу),
 * после чего владелец меняется на покупателя.
 * Также считается лимит покупок на пользователя.
 *
 * Как проверять:
 * 1) Купи билет адресом A
 * 2) A выставляет на перепродажу
 * 3) Адрес B вызывает buyResaleTicket(ticketId) с value=resalePriceWei
 * 4) owner станет B, продавец A получит ETH
 */
function buyResaleTicket(uint256 ticketId) external payable ticketExists(ticketId) {
    Ticket storage t = tickets[ticketId];
    EventData storage e = eventsData[t.eventId];

    require(t.onResale, "Ticket not on resale");
    require(!t.used, "Ticket already used");
    require(msg.value >= t.resalePriceWei, "Not enough ETH");

    // антиспекуляция: лимит покупок (если задан)
    if (e.maxTicketsPerUser > 0) {
        require(boughtCount[t.eventId][msg.sender] < e.maxTicketsPerUser, "Purchase limit reached");
    }

    address seller = t.owner;

    (bool ok, ) = seller.call{value: t.resalePriceWei}("");
    require(ok, "Payment to seller failed");

    t.owner = msg.sender;
    t.onResale = false;
    t.resalePriceWei = 0;

    boughtCount[t.eventId][msg.sender] += 1;

    emit TicketResold(ticketId, seller, msg.sender, t.resalePriceWei);
}

/**
 * @dev Проверка подлинности и валидности билета (как при сканировании QR).
 * Возвращает:
 * - exists: есть ли билет
 * - eventId: к какому событию относится
 * - owner: кто владелец
 * - used: использован ли
 * - validNow: "валиден сейчас" (не использован)
 *
 * Как проверять:
 * 1) verifyTicket(ticketId) до покупки: owner=организатор, used=false
 * 2) после покупки: owner=покупатель
 * 3) после markTicketUsed: used=true, validNow=false
 */
function verifyTicket(uint256 ticketId)
    external
    view
    returns (bool exists, uint256 eventId, address owner, bool used, bool validNow)
{
    Ticket storage t = tickets[ticketId];
    if (!t.exists) {
        return (false, 0, address(0), false, false);
    }
    bool v = t.exists && !t.used;
    return (true, t.eventId, t.owner, t.used, v);
}

/**
 * @dev Организатор отмечает билет как использованный (вход на мероприятие).
 * Это аналог "пропуска по QR": после сканирования организатор фиксирует used=true.
 *
 * Как проверять:
 * 1) Создай билет, купи его
 * 2) от имени организатора вызови markTicketUsed(ticketId)
 * 3) verifyTicket покажет used=true
 * 4) повторный markTicketUsed -> ошибка
 */
function markTicketUsed(uint256 ticketId) external ticketExists(ticketId) {
    Ticket storage t = tickets[ticketId];
    EventData storage e = eventsData[t.eventId];

    require(msg.sender == e.organizer, "Only organizer can mark used");
    require(!t.used, "Already used");

    t.used = true;
    emit TicketUsed(ticketId, msg.sender);
}







}